//! The screen (`venomx attach`): the app, its key handling and shared state,
//! pane borders, the top line, pickers, copy mode, the key line, toasts
//! and the frames every surface draws. `host/` is the host terminal.

pub const host = @import("host/root.zig");
pub const app = @import("app.zig");
pub const app_keys = @import("app_keys.zig");
pub const attach = @import("attach.zig");
pub const command_prompt = @import("command_prompt.zig");
pub const confirm_close = @import("confirm_close.zig");
pub const copy_mode = @import("copy_mode.zig");
pub const drawer_resize = @import("drawer_resize.zig");
pub const exec = @import("exec.zig");
pub const fangs = @import("fangs.zig");
pub const float_place = @import("float_place.zig");
pub const key_line = @import("key_line.zig");
pub const layout = @import("layout.zig");
pub const leader_overlay = @import("leader_overlay.zig");
pub const LinePaste = @import("LinePaste.zig");
pub const log = @import("log.zig");
pub const NewSessionBox = @import("NewSessionBox.zig");
pub const overlays = @import("overlays.zig");
pub const pane_border = @import("pane_border.zig");
pub const pane_draw = @import("pane_draw.zig");
pub const pane_text = @import("pane_text.zig");
pub const picker = @import("picker.zig");
pub const prompt_box = @import("prompt_box.zig");
pub const PaneView = @import("PaneView.zig");
pub const RenderPace = @import("RenderPace.zig");
pub const sessions_segment = @import("sessions_segment.zig");
pub const shared_state = @import("shared_state.zig");
pub const status_tray = @import("status_tray.zig");
pub const style = @import("style.zig");
pub const surface_frame = @import("surface_frame.zig");
pub const toast = @import("toast.zig");
pub const toast_stack = @import("toast_stack.zig");
pub const top_line = @import("top_line.zig");

test {
    _ = @import("host/root.zig");
    _ = @import("app.zig");
    _ = @import("app_keys.zig");
    _ = @import("attach.zig");
    _ = @import("attach_tests.zig");
    _ = @import("command_prompt.zig");
    _ = @import("confirm_close.zig");
    _ = @import("copy_mode.zig");
    _ = @import("drawer_resize.zig");
    _ = @import("exec.zig");
    _ = @import("fangs.zig");
    _ = @import("float_place.zig");
    _ = @import("key_line.zig");
    _ = @import("layout.zig");
    _ = @import("leader_overlay.zig");
    _ = @import("LinePaste.zig");
    _ = @import("log.zig");
    _ = @import("NewSessionBox.zig");
    _ = @import("overlays.zig");
    _ = @import("pane_border.zig");
    _ = @import("pane_draw.zig");
    _ = @import("pane_text.zig");
    _ = @import("picker.zig");
    _ = @import("pickers_tests.zig");
    _ = @import("prompt_box.zig");
    _ = @import("PaneView.zig");
    _ = @import("RenderPace.zig");
    _ = @import("sessions_segment.zig");
    _ = @import("shared_state.zig");
    _ = @import("status_line_tests.zig");
    _ = @import("status_tray.zig");
    _ = @import("style.zig");
    _ = @import("surface_frame.zig");
    _ = @import("theme_tests.zig");
    _ = @import("toast.zig");
    _ = @import("toast_stack.zig");
    _ = @import("top_line.zig");
    _ = @import("top_line_tests.zig");
}
