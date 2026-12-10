import { ControlKey, KeyboardMode, type KeyEvent } from "./generated/message";

interface Shortcut {
  id: string;
  label: string;
  default?: boolean;
  key: ControlKey | string;
  modifiers: ControlKey[];
}

const mac: Shortcut[] = [
  { id: "mac-switch", label: "⌘Tab", key: ControlKey.Tab, modifiers: [ControlKey.Meta], default: true },
  { id: "mac-search", label: "⌘Space", key: ControlKey.Space, modifiers: [ControlKey.Meta], default: true },
  { id: "mac-windows", label: "⌘`", key: "`", modifiers: [ControlKey.Meta] },
  { id: "mac-close", label: "⌘W", key: "w", modifiers: [ControlKey.Meta] },
  { id: "mac-force-quit", label: "⌥⌘Esc", key: ControlKey.Escape, modifiers: [ControlKey.Alt, ControlKey.Meta] },
];

const windows: Shortcut[] = [
  { id: "win-files", label: "Win+E", key: "e", modifiers: [ControlKey.Meta], default: true },
  { id: "win-desktop", label: "Win+D", key: "d", modifiers: [ControlKey.Meta] },
  { id: "win-tasks", label: "Ctrl+Shift+Esc", key: ControlKey.Escape, modifiers: [ControlKey.Control, ControlKey.Shift] },
];

const switchApps: Shortcut = {
  id: "alt-tab", label: "Alt+Tab", key: ControlKey.Tab, modifiers: [ControlKey.Alt], default: true,
};
const generic: Shortcut[] = [
  switchApps,
  { id: "find", label: "Ctrl+F", key: "f", modifiers: [ControlKey.Control] },
];

export function availableShortcuts(platform: string): readonly Shortcut[] {
  if (platform === "Mac OS") return mac;
  if (platform === "Windows") return [switchApps, ...windows];
  return generic;
}

export function activeShortcuts(platform: string, saved?: readonly string[]): readonly Shortcut[] {
  return availableShortcuts(platform).filter((shortcut) =>
    saved ? saved.includes(shortcut.id) : shortcut.default);
}

export function shortcutKeyEvent(shortcut: Shortcut): Partial<KeyEvent> {
  return {
    press: true,
    mode: KeyboardMode.Legacy,
    modifiers: shortcut.modifiers,
    ...(typeof shortcut.key === "string" ? { chr: shortcut.key.charCodeAt(0) } : { control_key: shortcut.key }),
  };
}
