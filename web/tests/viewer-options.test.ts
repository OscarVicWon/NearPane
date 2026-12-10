import { expect, test } from "bun:test";
import { ControlKey, DisplayInfo, ImageQuality, KeyboardMode } from "../src/generated/message";
import { ReceiveMeter } from "../src/receive-meter";
import { activeShortcuts, shortcutKeyEvent } from "../src/shortcuts";
import { loadViewerPreferences, preferredDisplay, saveViewerPreferences } from "../src/viewer-preferences";

test("display and shortcuts are saved for one host and work if storage is blocked", () => {
  const entries = new Map<string, string>();
  const storage = {
    getItem: (key: string) => entries.get(key) ?? null,
    setItem: (key: string, value: string) => entries.set(key, value),
  };
  const prefs = { nativeSize: true, quality: ImageQuality.Best as const,
    display: { name: "Dell", x: -2560, y: 0 }, shortcuts: ["mac-close"] };
  saveViewerPreferences(storage, "host-a", prefs);
  expect(loadViewerPreferences(storage, "host-a")).toEqual(prefs);
  expect(loadViewerPreferences(storage, "host-b").quality).toBe(ImageQuality.Balanced);
  expect(loadViewerPreferences({ getItem() { throw new Error("blocked"); } }, "host-a").nativeSize).toBe(false);
  entries.set("nearpane-viewer:host-a", "broken");
  expect(loadViewerPreferences(storage, "host-a").display).toBeUndefined();
});

test("display preference follows rearrangement and falls back when the display is missing", () => {
  const create = (name: string, x: number) => DisplayInfo.create({ name, x, width: 2560, height: 1440 });
  const saved = { name: "Dell", x: -2560, y: 0 };
  expect(preferredDisplay([create("Dell", 0), create("Dell", -2560)], saved)).toBe(1);
  expect(preferredDisplay([create("Dell", 2560), create("Other", 0)], saved)).toBe(0);
  expect(preferredDisplay([create("Other", 0)], saved)).toBeUndefined();
});

test("combination shortcuts send a real key and modifiers, filtered for the remote platform", () => {
  const [mac] = activeShortcuts("Mac OS");
  expect(shortcutKeyEvent(mac)).toEqual({
    mode: KeyboardMode.Legacy, press: true, control_key: ControlKey.Tab, modifiers: [ControlKey.Meta],
  });
  const [windows] = activeShortcuts("Windows", ["mac-close", "win-files", "unknown"]);
  expect(shortcutKeyEvent(windows)).toEqual({
    mode: KeyboardMode.Legacy, press: true, chr: "e".charCodeAt(0), modifiers: [ControlKey.Meta],
  });
  expect(activeShortcuts("Mac OS", [])).toEqual([]);
});

test("received bitrate is based on video payload and falls to zero when idle", () => {
  const meter = new ReceiveMeter();
  expect(meter.sample(25_000, 0)).toBeUndefined();
  expect(meter.sample(37_500, 500)).toBeUndefined();
  expect(meter.sample(0, 1_000)).toBe(500);
  expect(meter.sample(0, 2_000)).toBe(0);
});
