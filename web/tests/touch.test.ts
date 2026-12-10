import { expect, test } from "bun:test";
import { TouchControls, type TouchAction } from "../src/touch";

test("trackpad lifts and repositions without clicking or moving to the finger's absolute position", () => {
  const events: TouchAction[] = [];
  const touch = new TouchControls((event) => events.push(event), true);
  touch.update([{ x: 20, y: 12 }], "start", 0);
  touch.update([{ x: 40, y: 10 }], "move", 40);
  touch.update([], "end", 90);
  touch.update([{ x: 200, y: 150 }], "start", 110);
  touch.update([{ x: 210, y: 150 }], "move", 140);
  touch.update([], "end", 190);
  expect(events).toEqual([
    { type: "relative", x: 20, y: -2, dragging: false },
    { type: "relative", x: 10, y: 0, dragging: false },
  ]);
});

test("trackpad taps in place, double-tap drags and cancellation releases the button", () => {
  const events: TouchAction[] = [];
  const touch = new TouchControls((event) => events.push(event), true);
  touch.update([{ x: 2, y: 2 }], "start", 0);
  touch.update([], "end", 30);
  touch.update([{ x: 80, y: 80 }], "start", 230);
  touch.update([{ x: 80, y: 90 }], "move", 270);
  touch.cancel();
  touch.update([{ x: 2, y: 2 }, { x: 20, y: 2 }], "start", 290);
  touch.update([], "end", 320);
  expect(events).toEqual([
    { type: "cursor-button", button: 0, down: true },
    { type: "cursor-button", button: 0, down: false },
    { type: "cursor-button", button: 0, down: true },
    { type: "relative", x: 0, y: 10, dragging: true },
    { type: "cursor-button", button: 0, down: false },
    { type: "cursor-button", button: 2, down: true },
    { type: "cursor-button", button: 2, down: false },
  ]);
});

const start = { x: 10, y: 20 };
const second = { x: 30, y: 20 };

test("one-finger tap and drag release exactly one remote button", () => {
  const actions: TouchAction[] = [];
  const touch = new TouchControls((action) => actions.push(action));
  touch.update([start], "start");
  expect(actions).toEqual([]);
  touch.update([], "end");
  expect(actions).toEqual([{ type: "down", point: start, button: 0 }, { type: "up", point: start, button: 0 }]);
  actions.length = 0;
  touch.update([start], "start");
  touch.update([{ x: 21, y: 21 }], "move");
  touch.update([], "cancel");
  expect(actions.map((action) => action.type)).toEqual(["down", "move", "up"]);
});

test("two fingers right-click or scroll without a left-click", () => {
  const actions: TouchAction[] = [];
  const touch = new TouchControls((action) => actions.push(action));
  touch.update([start], "start");
  touch.update([start, second], "start");
  touch.update([start], "end");
  touch.update([], "end");
  expect(actions).toEqual([
    { type: "down", point: { x: 20, y: 20 }, button: 2 },
    { type: "up", point: { x: 20, y: 20 }, button: 2 },
  ]);
  actions.length = 0;
  touch.update([start, second], "start");
  touch.update([{ x: 10, y: 34 }, { x: 30, y: 34 }], "move");
  touch.update([], "end");
  expect(actions).toEqual([{ type: "wheel", x: 0, y: -14 }]);
});
