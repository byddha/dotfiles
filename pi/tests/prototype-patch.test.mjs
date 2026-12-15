import assert from "node:assert/strict";
import { test } from "node:test";
import { disposeAll, patch } from "../lib/prototype-patch.js";

class Base {
  inherited() { return "base"; }
}
class Target extends Base {
  own() { return "own"; }
}

test("replaces and adds methods, then restores own, inherited and added slots", () => {
  const prototype = Target.prototype;
  const own = prototype.own;
  const restore = patch("test", prototype, {
    replace: {
      own: (original) => function () { return `patched ${original.call(this)}`; },
      inherited: (original) => function () { return `patched ${original.call(this)}`; },
    },
    add: { extra() { return "extra"; } },
  });
  const instance = new Target();
  assert.deepEqual([instance.own(), instance.inherited(), instance.extra()], ["patched own", "patched base", "extra"]);
  restore();
  assert.equal(prototype.own, own);
  assert.equal(Object.hasOwn(prototype, "inherited"), false);
  assert.equal(Object.hasOwn(prototype, "extra"), false);
});

test("validates every method before installing any", () => {
  const prototype = Target.prototype;
  const own = prototype.own;
  assert.throws(() => patch("test", prototype, {
    replace: { own: () => function () {}, missing: () => function () {} },
  }), /test: Target\.missing is unavailable/);
  assert.equal(prototype.own, own);
  assert.throws(() => patch("test", prototype, { add: { own() {} } }), /test: Target\.own is already defined/);
});

test("restoring a slot replaced by another patch reports it and restores the rest", () => {
  const prototype = Target.prototype;
  const own = prototype.own;
  const restore = patch("test", prototype, {
    replace: { own: () => function () {}, inherited: () => function () {} },
  });
  const foreign = function () {};
  prototype.inherited = foreign;
  assert.throws(restore, /test: Target\.inherited replaced by another patch; left in place/);
  assert.equal(prototype.own, own);
  assert.equal(prototype.inherited, foreign);
  delete prototype.inherited;
});

test("disposeAll runs every disposer and rethrows the failures", () => {
  const calls = [];
  assert.throws(() => disposeAll("test", [
    () => calls.push(1),
    () => { throw new Error("first"); },
    () => calls.push(3),
  ]), /^Error: first$/);
  assert.throws(() => disposeAll("test", [
    () => { throw new Error("a"); },
    () => { throw new Error("b"); },
  ]), (error) => error instanceof AggregateError && error.message === "test: a; b");
  assert.deepEqual(calls, [1, 3]);
});
