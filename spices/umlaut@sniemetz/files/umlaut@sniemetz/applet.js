const Applet     = imports.ui.applet;
const PopupMenu  = imports.ui.popupMenu;
const Main       = imports.ui.main;
const Util       = imports.misc.util;
const Mainloop   = imports.mainloop;
const GLib       = imports.gi.GLib;
const Pango      = imports.gi.Pango;
const Gettext    = imports.gettext;

const UUID = "umlaut@sniemetz";

Gettext.bindtextdomain(UUID, GLib.get_home_dir() + "/.local/share/locale");
function _(str) {
  const t = Gettext.dgettext(UUID, str);
  return t !== str ? t : Gettext.gettext(str);
}

const POLL_SECONDS    = 3;
const MAX_ERROR_CHARS = 300;
const SERVICE         = "umlaut";
const SYSTEM_DIR      = "/usr/local/bin/umlaut-scripts";  // personal-repo install
const USER_CONFIG_DIR = GLib.get_home_dir() + "/.config/umlaut";
const UNIT_FILE       = GLib.get_home_dir() + "/.config/systemd/user/umlaut.service";

// Ported from applet/umlaut_applet.py (_STATE table). Per state: menu label,
// icon state, and which control items are shown / enabled.
const STATES = {
  active:   { label: "🟢 Running",           icon: "active",   start: [true,  false], stop: [true,  true],  restart: [true,  true]  },
  inactive: { label: "⚪ Stopped",            icon: "inactive", start: [true,  true],  stop: [true,  false], restart: [true,  false] },
  failed:   { label: "🔴 Failed to start",   icon: "error",    start: [true,  true],  stop: [false, false], restart: [false, false] },
  error:    { label: "🔴 Error - check log", icon: "error",    start: [true,  true],  stop: [false, false], restart: [false, false] },
  setup:    { label: "⚙ Setup required",     icon: "inactive", start: [false, false], stop: [false, false], restart: [false, false] },
  conflict: { label: "⚠ Conflicts with system install", icon: "error", start: [false, false], stop: [false, false], restart: [false, false] },
};

function toStr(x) {
  if (typeof x === "string") return x;
  try { return new TextDecoder().decode(x); } catch (e) { return String(x); }
}

// Run a command (no shell); cb(stdout, stderr, exitCode).
function run(cmd, cb) {
  Util.spawnCommandLineAsyncIO(cmd, (out, err, code) => cb(toStr(out).trim(), toStr(err).trim(), code));
}

// "2026-12-12 14:49:42,180 - umlaut - ERROR - msg" -> "msg", capped in length.
function cleanLogLine(line) {
  let m = line.replace(/^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d,\d+ - \S+ - (ERROR|FATAL|CRITICAL|WARNING|INFO) - /, "");
  return m.length > MAX_ERROR_CHARS ? m.slice(0, MAX_ERROR_CHARS - 1) + "…" : m;
}

function readJson(path) {
  try {
    const [ok, bytes] = GLib.file_get_contents(path);
    return ok ? JSON.parse(toStr(bytes)) : null;
  } catch (e) {
    return null;
  }
}

class UmlautApplet extends Applet.IconApplet {
  constructor(metadata, orientation, panelHeight, instanceId) {
    super(orientation, panelHeight, instanceId);
    this.metadata = metadata;
    this.appletDir = metadata.path;
    // Bundled layout (see docs/cinnamon-applet.md): daemon files in daemon/, icons in icons/
    this.daemonDir = this.appletDir + "/daemon";
    this.iconDir = this.appletDir + "/icons";

    this.setAllowedLayout(Applet.AllowedLayout.BOTH);

    this.state = "inactive";
    this.expectedRunning = null;   // what we expect after the last Start/Stop
    this.configError = false;      // sticky failed state (stops polling)
    this.configErrorMsg = "";
    this.pollId = 0;
    this.destroyed = false;

    this._buildMenu();
    this._applyState("inactive");
    this._firstTick = true;
    this._startPolling();
    this._tick();
  }

  // ── Menu ────────────────────────────────────────────────────────────────
  _buildMenu() {
    this.menuManager = new PopupMenu.PopupMenuManager(this);
    // Cinnamon stores the panel side as _orientation; `orientation` is undefined
    // and gives a popup anchored at 0,0 (NaN allocation).
    this.menu = new Applet.AppletPopupMenu(this, this._orientation);
    this.menuManager.addMenu(this.menu);

    // Info lines: not clickable, but still "reactive" so the theme does not
    // draw them in the dim insensitive colour (reactive:false did).
    const info = { reactive: true, activate: false, hover: false };
    this.statusItem = new PopupMenu.PopupMenuItem(_("Status: Checking..."), info);
    this.errorItem = new PopupMenu.PopupMenuItem("", info);
    // Long error lines wrap inside a bounded width instead of widening the menu
    this.errorItem.label.clutter_text.set_line_wrap(true);
    this.errorItem.label.clutter_text.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR);
    this.errorItem.label.set_style("max-width: 24em;");
    this.setupItem = new PopupMenu.PopupMenuItem(_("Set up Ümlaut..."));
    this.startItem = new PopupMenu.PopupMenuItem(_("Start"));
    this.stopItem = new PopupMenu.PopupMenuItem(_("Stop"));
    this.restartItem = new PopupMenu.PopupMenuItem(_("Restart"));
    this.configureItem = new PopupMenu.PopupMenuItem(_("Configure..."));

    this.setupItem.connect("activate", () => this._onSetup());
    this.startItem.connect("activate", () => this._onControl("start", true));
    this.stopItem.connect("activate", () => this._onControl("stop", false));
    this.restartItem.connect("activate", () => this._onControl("restart", true));
    this.configureItem.connect("activate", () => this._onConfigure());

    this.menu.addMenuItem(this.statusItem);
    this.menu.addMenuItem(this.errorItem);
    this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
    this.menu.addMenuItem(this.setupItem);
    this.menu.addMenuItem(this.startItem);
    this.menu.addMenuItem(this.stopItem);
    this.menu.addMenuItem(this.restartItem);
    this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
    this.menu.addMenuItem(this.configureItem);
  }

  on_applet_clicked() {
    this.menu.toggle();
  }

  // ── Icons ───────────────────────────────────────────────────────────────
  // icon_set is read from the daemon's settings file on every refresh so a
  // change in the config manager shows up without reloading the applet.
  _iconSet() {
    const s = readJson(USER_CONFIG_DIR + "/settings.config.json");
    return ((s && s.icon_set) || "default").toLowerCase();
  }

  _iconPath(iconState) {
    for (const set of [this._iconSet(), "default"]) {
      for (const dir of [USER_CONFIG_DIR + "/icons", this.iconDir]) {
        const p = `${dir}/${set}.${iconState}.png`;
        if (GLib.file_test(p, GLib.FileTest.EXISTS)) return p;
      }
    }
    return null;
  }

  _setIcon(iconState) {
    const p = this._iconPath(iconState);
    if (p) this.set_applet_icon_path(p);
    else this.set_applet_icon_symbolic_name(iconState === "error" ? "dialog-error-symbolic" : "input-keyboard-symbolic");
  }

  // ── State ───────────────────────────────────────────────────────────────
  _applyState(state) {
    this.state = state;
    const s = STATES[state];
    this.statusItem.label.set_text(s.label);
    this.set_applet_tooltip("Ümlaut: " + s.label);
    this._setIcon(s.icon);

    const msg = (state === "failed" || state === "error") ? this.configErrorMsg :
                state === "conflict" ? _("Uninstall the system version first.") :
                state === "setup" ? _("Daemon service is not installed yet.") : "";
    this.errorItem.label.set_text(msg);
    this.errorItem.actor.visible = msg !== "";

    this.setupItem.actor.visible = state === "setup";
    for (const [item, key] of [[this.startItem, "start"], [this.stopItem, "stop"], [this.restartItem, "restart"]]) {
      item.actor.visible = s[key][0];
      item.setSensitive(s[key][1]);
    }
    this.configureItem.setSensitive(state !== "conflict");
  }

  // Refuse to run next to the personal-repo (system) install: both would write
  // the same ~/.config/systemd/user/umlaut.service. Re-checked on every poll so
  // the state clears itself once the system install is removed.
  _tick() {
    if (this.destroyed) return;
    if (GLib.file_test(SYSTEM_DIR + "/umlaut_daemon.py", GLib.FileTest.EXISTS)) {
      if (this.state !== "conflict") this._applyState("conflict");
      return;
    }
    // The tray process can outlive an uninstall; check it at load and while in conflict.
    if (this._firstTick || this.state === "conflict") {
      this._firstTick = false;
      run("pgrep -f umlaut_applet.py", (out, err, code) => {
        if (this.destroyed) return;
        if (code === 0 && out !== "") {
          if (this.state !== "conflict") this._applyState("conflict");
          return;
        }
        this._updateStatus();
      });
      return;
    }
    this._updateStatus();
  }

  _startPolling() {
    if (this.pollId) return;
    this.pollId = Mainloop.timeout_add_seconds(POLL_SECONDS, () => {
      if (this.configError) { this.pollId = 0; return false; }  // sticky failed: stop polling
      this._tick();
      return true;
    });
  }

  _updateStatus() {
    if (!GLib.file_test(UNIT_FILE, GLib.FileTest.EXISTS)) {
      this._applyState("setup");
      return;
    }
    run(`systemctl --user show ${SERVICE} -p ActiveState -p SubState`, (out) => {
      if (this.destroyed) return;
      const p = {};
      for (const line of out.split("\n")) {
        const i = line.indexOf("=");
        if (i > 0) p[line.slice(0, i)] = line.slice(i + 1);
      }
      let raw;
      if (p.ActiveState === "active") raw = "active";
      // auto-restart = crashed and waiting for systemd's Restart= timer
      else if (p.ActiveState === "failed" || (p.ActiveState === "activating" && p.SubState === "auto-restart")) raw = "failed";
      else if (p.ActiveState === "activating" || p.ActiveState === "reloading") return;  // transient: keep current state
      else raw = "inactive";
      this._resolveState(raw);
    });
  }

  // Same transitions as the tray applet's _update_status.
  _resolveState(raw) {
    if (raw === "failed") {
      this.configError = true;
      if (!this.configErrorMsg) {
        run(`journalctl --user -u ${SERVICE} -n 20 --no-pager -o cat`, (out) => {
          if (this.destroyed) return;
          const lines = out.split("\n").filter((l) => l.trim() !== "");
          const errs = lines.filter((l) => l.includes("ERROR") || l.includes("FATAL"));
          this.configErrorMsg = cleanLogLine((errs.length ? errs[errs.length - 1] : lines[lines.length - 1]) || _("Daemon failed to start"));
          this._applyState("failed");
        });
      } else {
        this._applyState("failed");
      }
      return;
    }
    // After a failure stay in the failed UI until the daemon is really active
    if (this.configError && raw !== "active") {
      this._applyState("failed");
      return;
    }
    this.configError = false;
    this.configErrorMsg = "";

    if (this.expectedRunning === true && raw !== "active") {
      this.expectedRunning = null;
      this._applyState("error");
    } else if (this.expectedRunning === false && raw === "active") {
      this.expectedRunning = null;
      this._applyState("error");
    } else {
      this._applyState(raw);
    }
  }

  // ── Actions ─────────────────────────────────────────────────────────────
  _onControl(verb, expectRunning) {
    this.expectedRunning = expectRunning;
    run(`systemctl --user ${verb} ${SERVICE}`, (out, err, code) => {
      if (this.destroyed) return;
      if (code !== 0) {
        this._updateStatus();   // may flip to the sticky failed state
        if (!this.configError)
          Main.notifyError(_("Ümlaut"), `${verb}: ${err || _("command failed")}`);
        this.expectedRunning = null;
        return;
      }
      if (expectRunning) {
        this.configError = false;
        this.configErrorMsg = "";
        this._startPolling();
      }
      this._updateStatus();
    });
  }

  _onConfigure() {
    // Single instance: close a running manager first, then launch.
    const script = this.daemonDir + "/umlaut_config_manager.py";
    run("pkill -f umlaut_config_manager.py", () => {
      if (this.destroyed) return;
      try {
        Util.spawn(["python3", script]);
      } catch (e) {
        Main.notifyError(_("Ümlaut"), _("Failed to open config manager: ") + e.message);
      }
    });
  }

  _onSetup() {
    // TODO: first-run setup via pkexec (udev uaccess rule, packages, unit file).
    Main.notify(_("Ümlaut"), _("Setup is not implemented yet."));
  }

  on_applet_removed_from_panel() {
    this.destroyed = true;
    if (this.pollId) {
      Mainloop.source_remove(this.pollId);
      this.pollId = 0;
    }
  }
}

function main(metadata, orientation, panelHeight, instanceId) {
  return new UmlautApplet(metadata, orientation, panelHeight, instanceId);
}
