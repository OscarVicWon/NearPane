import type { TouchPoint } from "./touch";

export function trackpadArea(
  canvas: Pick<DOMRectReadOnly, "left" | "top" | "width" | "height">,
  viewport: Pick<DOMRectReadOnly, "left" | "top" | "right" | "bottom">,
  display: { x: number; y: number; width: number; height: number },
) {
  const scale = Math.min(canvas.width / display.width, canvas.height / display.height);
  const left = canvas.left + (canvas.width - display.width * scale) / 2;
  const top = canvas.top + (canvas.height - display.height * scale) / 2;
  const minX = Math.max(0, Math.ceil((viewport.left - left) / scale));
  const minY = Math.max(0, Math.ceil((viewport.top - top) / scale));
  const maxX = Math.min(display.width - 1, Math.floor((viewport.right - left - 1) / scale));
  const maxY = Math.min(display.height - 1, Math.floor((viewport.bottom - top - 1) / scale));
  return {
    move(point: TouchPoint | undefined, x: number, y: number): TouchPoint {
      const originX = point ? point.x - display.x : (minX + maxX) / 2;
      const originY = point ? point.y - display.y : (minY + maxY) / 2;
      return {
        x: display.x + Math.max(minX, Math.min(maxX, originX + x / scale)),
        y: display.y + Math.max(minY, Math.min(maxY, originY + y / scale)),
      };
    },
    toViewport(point: TouchPoint): TouchPoint {
      return {
        x: left - viewport.left + (point.x - display.x) * scale,
        y: top - viewport.top + (point.y - display.y) * scale,
      };
    },
  };
}

export function nativeCanvasLayout(
  viewportWidth: number,
  viewportHeight: number,
  screenWidth: number,
  screenHeight: number,
  pixelRatio: number,
  offset: TouchPoint,
) {
  const width = screenWidth / pixelRatio;
  const height = screenHeight / pixelRatio;
  const horizontalRange = Math.max(0, (width - viewportWidth) / 2);
  const verticalRange = Math.max(0, (height - viewportHeight) / 2);
  const x = horizontalRange === 0 ? 0 : Math.max(-horizontalRange, Math.min(horizontalRange, offset.x));
  const y = verticalRange === 0 ? 0 : Math.max(-verticalRange, Math.min(verticalRange, offset.y));
  return {
    width,
    height,
    left: (viewportWidth - width) / 2 - x,
    top: (viewportHeight - height) / 2 - y,
    offset: { x, y },
  };
}
