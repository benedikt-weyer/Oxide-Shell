//! The password prompt: a dimmed full-screen overlay layer surface with a
//! centred dialog, mirrored on every monitor. Only one dialog is shown at a
//! time; further requests queue.

use std::collections::{BTreeSet, VecDeque};
use std::sync::Mutex;

use futures::channel::mpsc::UnboundedReceiver;
use iced::widget::{button, column, container, row, text, text_input};
use iced::{Background, Border, Color, Element, Event, Font, Length, Subscription, Task, Theme};
use iced::{event, font, keyboard, mouse, widget, window};
use iced_exwlshell::reexport::{
    Anchor, KeyboardInteractivity, Layer, LayerSize, NewLayerShellSettings, OutputOption,
};
use iced_exwlshell::settings::{LayerShellSettings, Settings, StartMode};
use iced_exwlshell::shell::{self, ShellEvent, ShellReceiver};
use iced_exwlshell::{daemon, to_exwlshell_message};
use tokio::sync::mpsc::UnboundedSender;

use crate::protocol::{Answer, Request, UiEvent};

const NAMESPACE: &str = "iron-polkit";
const PASSWORD_ID: &str = "iron-polkit-password";
const RETRY_TEXT: &str = "Sorry, that didn't work. Please try again.";

#[to_exwlshell_message]
#[derive(Debug, Clone)]
enum Message {
    Agent(UiEvent),
    /// A monitor was connected (its `wl_registry` global name).
    OutputAdded(u32),
    OutputRemoved(u32),
    /// The runtime finished creating one of our surfaces.
    SurfaceReady(window::Id),
    /// A click landed outside every control, which unfocuses the input.
    Refocus,
    Input(String),
    Submit,
    Cancel,
}

struct Status {
    text: String,
    is_error: bool,
}

struct Prompt {
    text: String,
    echo: bool,
}

/// One monitor's copy of the dialog.
struct Surface {
    window: window::Id,
    /// `None` if no monitor was known yet and the compositor chose one.
    output: Option<u32>,
}

struct Dialog {
    request: Request,
    answers: UnboundedSender<Answer>,
    /// Empty while the dialog is queued. All of them show this same state, so
    /// typing on one monitor shows up on the others.
    surfaces: Vec<Surface>,
    prompt: Option<Prompt>,
    status: Option<Status>,
    input: String,
    /// A response was sent and PAM hasn't come back with a verdict yet.
    busy: bool,
}

struct App {
    dialogs: VecDeque<Dialog>,
    /// Connected monitors, by `wl_registry` global name.
    outputs: BTreeSet<u32>,
    shell_events: ShellReceiver,
}

fn open_surface(output: Option<u32>) -> (Surface, Task<Message>) {
    let (window, open) = Message::layershell_open(NewLayerShellSettings {
        size: LayerSize::FILL,
        layer: Layer::Overlay,
        anchor: Anchor::all(),
        exclusive_zone: Some(-1),
        // The compositor sends the keyboard to one of the exclusive surfaces;
        // which one doesn't matter, as they share the dialog's state.
        keyboard_interactivity: KeyboardInteractivity::Exclusive,
        output_option: output.map_or(OutputOption::Active, OutputOption::GlobalName),
        namespace: Some(NAMESPACE.to_owned()),
        ..Default::default()
    });
    (Surface { window, output }, open)
}

fn close_surfaces(surfaces: impl IntoIterator<Item = Surface>) -> Task<Message> {
    Task::batch(
        surfaces
            .into_iter()
            .map(|surface| Task::done(Message::RemoveWindow(surface.window))),
    )
}

/// Runs in every window, so the input is focused on whichever surface has the keyboard.
fn focus_input() -> Task<Message> {
    widget::operation::focus(PASSWORD_ID)
}

impl App {
    fn new(shell_events: ShellReceiver) -> Self {
        Self {
            dialogs: VecDeque::new(),
            outputs: BTreeSet::new(),
            shell_events,
        }
    }

    fn dialog_mut(&mut self, cookie: &str) -> Option<&mut Dialog> {
        self.dialogs
            .iter_mut()
            .find(|dialog| dialog.request.cookie == cookie)
    }

    /// Shows the dialog at the front of the queue on every monitor it isn't on
    /// yet. The input is focused once each surface exists (`SurfaceReady`).
    fn open_front(&mut self) -> Task<Message> {
        let Some(dialog) = self.dialogs.front_mut() else {
            return Task::none();
        };

        if self.outputs.is_empty() {
            if !dialog.surfaces.is_empty() {
                return Task::none();
            }
            let (surface, open) = open_surface(None);
            dialog.surfaces.push(surface);
            return open;
        }

        // Would otherwise sit on top of the copy its monitor gets below.
        let unplaced = dialog
            .surfaces
            .extract_if(.., |surface| surface.output.is_none());
        let mut tasks = vec![close_surfaces(unplaced)];
        for &output in &self.outputs {
            if dialog
                .surfaces
                .iter()
                .all(|surface| surface.output != Some(output))
            {
                let (surface, open) = open_surface(Some(output));
                dialog.surfaces.push(surface);
                tasks.push(open);
            }
        }
        Task::batch(tasks)
    }

    fn on_output_removed(&mut self, output: u32) -> Task<Message> {
        self.outputs.remove(&output);
        let Some(dialog) = self.dialogs.front_mut() else {
            return Task::none();
        };
        let gone = dialog
            .surfaces
            .extract_if(.., |surface| surface.output == Some(output));
        close_surfaces(gone).chain(focus_input())
    }

    fn on_surface_ready(&self, window: window::Id) -> Task<Message> {
        let wanted = self
            .dialogs
            .iter()
            .flat_map(|dialog| &dialog.surfaces)
            .any(|surface| surface.window == window);
        if wanted {
            focus_input()
        } else {
            // The request ended before the surface existed, when closing it
            // had no effect yet. Left alone it would keep the keyboard.
            Task::done(Message::RemoveWindow(window))
        }
    }

    fn on_event(&mut self, event: UiEvent) -> Task<Message> {
        match event {
            UiEvent::Begin { request, answers } => {
                self.dialogs.push_back(Dialog {
                    request,
                    answers,
                    surfaces: Vec::new(),
                    prompt: None,
                    status: None,
                    input: String::new(),
                    busy: false,
                });
                self.open_front()
            }
            UiEvent::Prompt {
                cookie,
                prompt,
                echo,
            } => {
                if let Some(dialog) = self.dialog_mut(&cookie) {
                    dialog.prompt = Some(Prompt { text: prompt, echo });
                    dialog.busy = false;
                }
                focus_input()
            }
            UiEvent::Info {
                cookie,
                text,
                is_error,
            } => {
                if let Some(dialog) = self.dialog_mut(&cookie) {
                    dialog.status = Some(Status { text, is_error });
                }
                Task::none()
            }
            UiEvent::Retry { cookie } => {
                if let Some(dialog) = self.dialog_mut(&cookie) {
                    dialog.status = Some(Status {
                        text: RETRY_TEXT.to_owned(),
                        is_error: true,
                    });
                    dialog.prompt = None;
                    dialog.busy = false;
                }
                Task::none()
            }
            UiEvent::End { cookie } => {
                let Some(index) = self
                    .dialogs
                    .iter()
                    .position(|dialog| dialog.request.cookie == cookie)
                else {
                    return Task::none();
                };
                let close = match self.dialogs.remove(index) {
                    Some(dialog) => close_surfaces(dialog.surfaces),
                    None => Task::none(),
                };
                Task::batch([close, self.open_front()])
            }
        }
    }

    fn update(&mut self, message: Message) -> Task<Message> {
        match message {
            Message::Agent(event) => return self.on_event(event),
            Message::OutputAdded(output) => {
                self.outputs.insert(output);
                return self.open_front();
            }
            Message::OutputRemoved(output) => return self.on_output_removed(output),
            Message::SurfaceReady(window) => return self.on_surface_ready(window),
            Message::Refocus => return focus_input(),
            Message::Input(input) => {
                if let Some(dialog) = self.dialogs.front_mut()
                    && !dialog.busy
                {
                    dialog.input = input;
                }
            }
            Message::Submit => {
                if let Some(dialog) = self.dialogs.front_mut()
                    && dialog.prompt.is_some()
                    && !dialog.busy
                {
                    let response = std::mem::take(&mut dialog.input);
                    if dialog.answers.send(Answer::Response(response)).is_ok() {
                        dialog.busy = true;
                        dialog.prompt = None;
                        dialog.status = None;
                    }
                }
            }
            Message::Cancel => {
                // The agent replies with `End`, which is what removes the dialog.
                if let Some(dialog) = self.dialogs.front_mut() {
                    let _ = dialog.answers.send(Answer::Cancel);
                    dialog.busy = true;
                }
            }
            // Layer-shell actions are consumed by the runtime before reaching us.
            _ => {}
        }
        Task::none()
    }

    fn view(&self, window: window::Id) -> Element<'_, Message> {
        let Some(dialog) = self.dialogs.iter().find(|dialog| {
            dialog
                .surfaces
                .iter()
                .any(|surface| surface.window == window)
        }) else {
            return widget::space().into();
        };

        let backdrop = container(container(dialog_card(dialog)).style(card_style))
            .center_x(Length::Fill)
            .center_y(Length::Fill)
            .style(|_| container::Style {
                background: Some(Background::Color(Color::from_rgba(0.0, 0.0, 0.0, 0.55))),
                ..Default::default()
            });
        backdrop.into()
    }

    fn subscription(&self) -> Subscription<Message> {
        let input = event::listen_with(|event, status, _window| match event {
            Event::Keyboard(keyboard::Event::KeyPressed {
                key: keyboard::Key::Named(keyboard::key::Named::Escape),
                ..
            }) => Some(Message::Cancel),
            // The surface clicked on isn't necessarily the one with the
            // keyboard, so clicking an input can't be relied on to focus it.
            Event::Mouse(mouse::Event::ButtonPressed(_)) if status == event::Status::Ignored => {
                Some(Message::Refocus)
            }
            _ => None,
        });
        // Replays the monitors that are already connected.
        let shell = self.shell_events.listen().filter_map(|event| match event {
            ShellEvent::OutputAdded(output) => Some(Message::OutputAdded(output.id)),
            ShellEvent::OutputRemoved(output) => Some(Message::OutputRemoved(output.id)),
            ShellEvent::NewShell(info) => Some(Message::SurfaceReady(info.window)),
            _ => None,
        });
        Subscription::batch([input, shell])
    }
}

fn bold() -> Font {
    Font {
        weight: font::Weight::Bold,
        ..Font::DEFAULT
    }
}

fn card_style(theme: &Theme) -> container::Style {
    let palette = theme.extended_palette();
    container::Style {
        background: Some(Background::Color(palette.background.base.color)),
        border: Border {
            color: palette.background.strong.color,
            width: 1.0,
            radius: 16.0.into(),
        },
        ..Default::default()
    }
}

fn dialog_card(dialog: &Dialog) -> Element<'_, Message> {
    let request = &dialog.request;

    let mut content = column![
        text("Authentication required").size(22).font(bold()),
        text(&request.message).size(15),
    ]
    .spacing(6);

    // pkexec passes what it is about to run; other callers don't.
    for (label, key) in [("Program", "program"), ("Command", "command_line")] {
        if let Some(value) = request.details.get(key) {
            content = content.push(
                text(format!("{label}: {value}"))
                    .size(12)
                    .style(text::secondary),
            );
        }
    }
    content = content.push(text(&request.action_id).size(12).style(text::secondary));

    let (placeholder, secure) = match &dialog.prompt {
        Some(prompt) => (
            prompt.text.trim().trim_end_matches(':').trim(),
            !prompt.echo,
        ),
        None => ("Password", true),
    };
    let ready = dialog.prompt.is_some() && !dialog.busy;

    let mut input = text_input(placeholder, &dialog.input)
        .id(PASSWORD_ID)
        .secure(secure)
        .padding(10)
        .size(16);
    if ready {
        input = input.on_input(Message::Input).on_submit(Message::Submit);
    }

    let status: Element<'_, Message> = match (&dialog.status, dialog.busy) {
        (Some(status), _) if status.is_error => {
            text(&status.text).size(13).style(text::danger).into()
        }
        (Some(status), _) => text(&status.text).size(13).into(),
        (None, true) => text("Authenticating…")
            .size(13)
            .style(text::secondary)
            .into(),
        (None, false) => text("").size(13).into(),
    };

    content = content
        .push(text(format!("Authenticating as {}", request.user)).size(13))
        .push(input)
        .push(status)
        .push(
            row![
                button(text("Cancel"))
                    .on_press(Message::Cancel)
                    .style(button::secondary),
                button(text("Authenticate"))
                    .on_press_maybe(ready.then_some(Message::Submit))
                    .style(button::primary),
            ]
            .spacing(8),
        )
        .spacing(10);

    container(content).padding(24).width(420).into()
}

pub fn run(events: UnboundedReceiver<UiEvent>) -> anyhow::Result<()> {
    // `boot` is `Fn`, so the receiver has to be moved out from behind a lock.
    let events = Mutex::new(Some(events));
    let (shell_broadcast, shell_events) = shell::channel();

    daemon(
        move || {
            let events = events
                .lock()
                .ok()
                .and_then(|mut events| events.take())
                .expect("boot runs once");
            (
                App::new(shell_events.clone()),
                Task::stream(events).map(Message::Agent),
            )
        },
        NAMESPACE,
        App::update,
        App::view,
    )
    .subscription(App::subscription)
    .theme(|_: &App, _| Theme::CatppuccinMocha)
    .style(|_, theme: &Theme| iced::theme::Style {
        background_color: Color::TRANSPARENT,
        text_color: theme.palette().text,
    })
    .settings(Settings {
        id: Some(NAMESPACE.to_owned()),
        layer_settings: LayerShellSettings {
            // No surface until a request arrives.
            start_mode: StartMode::Background,
            ..Default::default()
        },
        shell_broadcast,
        ..Default::default()
    })
    .run()?;
    Ok(())
}
