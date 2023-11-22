// mixnode/src/gui/mod.rs
use cursive::Cursive;
use cursive::views::{Dialog, TextView};

pub fn run_gui() {
    let mut siv = Cursive::default();

    siv.add_layer(
        Dialog::new()
            .title("Nym Mixnode GUI")
            .padding((1, 1, 1, 0))
            .content(TextView::new("Hello, Nym Mixnode!"))
            .button("Quit", |s| s.quit()),
    );

    siv.run();
}