import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const SESSION_ID = /^[0-9a-f-]{36}$/i;

export default function (pi: ExtensionAPI) {
  pi.on("session_start", async (_event, ctx) => {
    const pane = process.env.TMUX_PANE;
    const id = ctx.sessionManager.getSessionId();
    if (!pane || !process.env.TMUX || !ctx.sessionManager.getSessionFile() || !SESSION_ID.test(id)) return;

    const result = await pi.exec("tmux", ["set-option", "-p", "-t", pane, "@pi_session_id", id], { timeout: 2000 });
    if (result.code !== 0 && ctx.hasUI) ctx.ui.notify("Failed to register Pi session with tmux-resurrect", "warning");
  });
}
