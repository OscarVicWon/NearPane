import { expect, test } from "bun:test";
import { mapCanvasPoint } from "../src/protocol";
import { nativeCanvasLayout } from "../src/viewport";

test("actual pixels respect Retina pixel density and clamp navigation to the captured area", () => {
  const layout = nativeCanvasLayout(834, 620, 2560, 1440, 2, { x: 900, y: -900 });
  expect(layout).toEqual({
    width: 1280, height: 720, left: -446, top: 0,
    offset: { x: 223, y: -50 },
  });
  const point = mapCanvasPoint(120 - layout.left, 220 - layout.top,
    layout.width, layout.height, 2560, 1440, -2560);
  expect(point).toEqual({ x: -1428, y: 440 });
});

test("a screen smaller than the viewer stays centred", () => {
  const layout = nativeCanvasLayout(1200, 834, 1920, 1080, 2, { x: 90, y: -90 });
  expect(layout).toEqual({
    width: 960, height: 540, left: 120, top: 147,
    offset: { x: 0, y: 0 },
  });
});
