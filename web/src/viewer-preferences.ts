import { ImageQuality, type DisplayInfo } from "./generated/message";

export interface DisplayPreference {
  name: string;
  x: number;
  y: number;
}

export interface ViewerPreferences {
  display?: DisplayPreference;
  quality: ImageQuality.Low | ImageQuality.Balanced | ImageQuality.Best;
  nativeSize: boolean;
  shortcuts?: string[];
}

export function loadViewerPreferences(storage: Pick<Storage, "getItem">, fingerprint: string): ViewerPreferences {
  const defaults = { quality: ImageQuality.Balanced as const, nativeSize: false };
  try {
    const saved = JSON.parse(storage.getItem(`nearpane-viewer:${fingerprint}`) ?? "{}");
    if (!saved || typeof saved !== "object") return defaults;
    const { display, quality, nativeSize, shortcuts } = saved;
    return {
      display: typeof display?.name === "string" && Number.isInteger(display.x) &&
        Number.isInteger(display.y) ? { name: display.name, x: display.x, y: display.y } : undefined,
      quality: quality === ImageQuality.Low || quality === ImageQuality.Best ? quality : defaults.quality,
      nativeSize: nativeSize === true,
      shortcuts: Array.isArray(shortcuts) ? shortcuts.filter((id: unknown) => typeof id === "string").slice(0, 12) : undefined,
    };
  } catch {
    return defaults;
  }
}

export function saveViewerPreferences(storage: Pick<Storage, "setItem">, fingerprint: string, prefs: ViewerPreferences): void {
  try {
    storage.setItem(`nearpane-viewer:${fingerprint}`, JSON.stringify({
      display: prefs.display,
      quality: prefs.quality,
      nativeSize: prefs.nativeSize,
      shortcuts: prefs.shortcuts,
    }));
  } catch {
    // Current-session preferences still work if storage is unavailable.
  }
}

export function preferredDisplay(displays: readonly DisplayInfo[], saved?: DisplayPreference): number | undefined {
  if (!saved) return undefined;
  const usable = (display: DisplayInfo) => display.width > 0 && display.height > 0;
  const exact = displays.findIndex((display) => usable(display) && display.name === saved.name &&
    display.x === saved.x && display.y === saved.y);
  if (exact >= 0) return exact;
  if (!saved.name) return undefined;
  const matches = displays.flatMap((display, index) => usable(display) && display.name === saved.name ? [index] : []);
  return matches.length === 1 ? matches[0] : undefined;
}
