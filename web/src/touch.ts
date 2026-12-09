export interface TouchPoint {
  x: number;
  y: number;
}

export type TouchAction =
  | { type: "down" | "move" | "up"; point: TouchPoint; button: 0 | 2 }
  | { type: "wheel"; x: number; y: number };

const dragThreshold = 6;

function center(points: readonly TouchPoint[]): TouchPoint {
  return {
    x: (points[0].x + points[1].x) / 2,
    y: (points[0].y + points[1].y) / 2,
  };
}

export class TouchControls {
  private mode: "idle" | "tap" | "drag" | "two" | "ignore" = "idle";
  private start: TouchPoint = { x: 0, y: 0 };
  private last = this.start;
  private scrolled = false;

  constructor(private readonly emit: (action: TouchAction) => void) {}

  update(points: readonly TouchPoint[], phase: "start" | "move" | "end" | "cancel"): void {
    if (phase === "cancel" || points.length > 2) {
      this.cancel();
      if (points.length) this.mode = "ignore";
      return;
    }
    if (points.length === 0) {
      if (this.mode === "tap") this.click(this.start, 0);
      if (this.mode === "drag") this.emit({ type: "up", point: this.last, button: 0 });
      if (this.mode === "two" && !this.scrolled) this.click(this.start, 2);
      this.mode = "idle";
      return;
    }
    if (this.mode === "ignore") return;

    if (points.length === 2) {
      const point = center(points);
      if (this.mode !== "two") {
        const wasDragging = this.mode === "drag";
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
    }
    if (phase !== "move") return;
    if (this.mode === "tap" && Math.hypot(point.x - this.start.x, point.y - this.start.y) >= dragThreshold) {
      this.mode = "drag";
      this.emit({ type: "down", point: this.start, button: 0 });
    }
    if (this.mode === "drag") {
      this.last = point;
      this.emit({ type: "move", point, button: 0 });
    }
  }

  cancel(): void {
    if (this.mode === "drag") this.emit({ type: "up", point: this.last, button: 0 });
    this.mode = "idle";
  }

  private click(point: TouchPoint, button: 0 | 2): void {
    this.emit({ type: "down", point, button });
    this.emit({ type: "up", point, button });
  }
}
