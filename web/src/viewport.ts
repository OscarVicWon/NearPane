import type { TouchPoint } from "./touch";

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
