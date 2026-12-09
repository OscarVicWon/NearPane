import { expect, test } from "bun:test";
import { TouchControls, type TouchAction } from "../src/touch";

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
