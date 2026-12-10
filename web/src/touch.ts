export interface TouchPoint {
  x: number;
  y: number;
}

export type TouchAction =
  | { type: "down" | "move" | "up"; point: TouchPoint; button: 0 | 2 }
  | { type: "relative"; x: number; y: number; dragging: boolean }
  | { type: "cursor-button"; down: boolean; button: 0 | 2 }
  | { type: "wheel"; x: number; y: number };

const dragThreshold = 6;
const doubleTapWindow = 320;

function center(points: readonly TouchPoint[]): TouchPoint {
  return {
    x: (points[0].x + points[1].x) / 2,
    y: (points[0].y + points[1].y) / 2,
  };
}

export class TouchControls {
  private mode: "idle" | "tap" | "move" | "drag" | "two" | "ignore" = "idle";
  private start: TouchPoint = { x: 0, y: 0 };
  private last = this.start;
  private scrolled = false;
  private lastTapAt: number | undefined;
  private dragOnMove = false;

  constructor(private readonly emit: (action: TouchAction) => void, private readonly trackpad = false) {}

  update(points: readonly TouchPoint[], phase: "start" | "move" | "end" | "cancel", time = performance.now()): void {
    if (phase === "cancel" || points.length > 2) {
      this.cancel();
      if (points.length) this.mode = "ignore";
      return;
    }
    if (points.length === 0) {
      if (this.mode === "tap") {
        this.click(this.start, 0);
        if (this.trackpad) this.lastTapAt = time;
      }
      if (this.mode === "drag") this.button(this.last, 0, false);
      if (this.mode === "two" && !this.scrolled) this.click(this.start, 2);
      this.mode = "idle";
      return;
    }
    if (this.mode === "ignore") return;

    if (points.length === 2) {
      const point = center(points);
      if (this.mode !== "two") {
        const wasDragging = this.mode === "drag" || this.mode === "move";
        this.cancel();
        this.mode = "two";
        this.start = this.last = point;
        this.scrolled = wasDragging;
      } else if (phase === "move") {
        const x = point.x - this.last.x;
        const y = point.y - this.last.y;
        if (this.scrolled || Math.hypot(x, y) >= dragThreshold) {
          this.scrolled = true;
          const moveX = Math.round(x);
          const moveY = Math.round(y);
          this.last = { x: this.last.x + moveX, y: this.last.y + moveY };
          if (moveX || moveY) this.emit({ type: "wheel", x: 0 - moveX, y: 0 - moveY });
        }
      }
      return;
    }

    const point = points[0];
    if (this.mode === "idle" && phase === "start") {
      this.mode = "tap";
      this.start = this.last = point;
      this.dragOnMove = this.trackpad && this.lastTapAt !== undefined &&
        time >= this.lastTapAt && time - this.lastTapAt <= doubleTapWindow;
      this.lastTapAt = undefined;
    }
    if (phase !== "move") return;
    if (this.mode === "tap" && Math.hypot(point.x - this.start.x, point.y - this.start.y) >= dragThreshold) {
      this.mode = this.trackpad && !this.dragOnMove ? "move" : "drag";
      if (this.mode === "drag") this.button(this.start, 0, true);
    }
    if (this.mode === "move" || this.mode === "drag") {
      if (this.trackpad) {
        this.emit({ type: "relative", x: point.x - this.last.x, y: point.y - this.last.y, dragging: this.mode === "drag" });
      } else {
        this.emit({ type: "move", point, button: 0 });
      }
      this.last = point;
    }
  }

  cancel(): void {
    if (this.mode === "drag") this.button(this.last, 0, false);
    this.mode = "idle";
    this.lastTapAt = undefined;
  }

  private click(point: TouchPoint, button: 0 | 2): void {
    this.button(point, button, true);
    this.button(point, button, false);
  }

  private button(point: TouchPoint, button: 0 | 2, down: boolean): void {
    if (this.trackpad) this.emit({ type: "cursor-button", down, button });
    else this.emit({ type: down ? "down" : "up", point, button });
  }
}
