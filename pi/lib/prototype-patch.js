// Every method is validated before any is installed, so a failed patch leaves the
// target untouched. Restoring a slot that another patch has since replaced would
// drop that patch, so such slots are reported instead.
export function patch(owner, target, { replace = {}, add = {} }) {
  const label = `${owner}: ${target.constructor?.name ?? "object"}`;
  const entries = [];
  for (const [name, create] of Object.entries(replace)) {
    const original = target[name];
    if (typeof original !== "function") throw new Error(`${label}.${name} is unavailable`);
    entries.push({ name, original, own: Object.hasOwn(target, name), hook: create(original) });
  }
  for (const [name, hook] of Object.entries(add)) {
    if (name in target) throw new Error(`${label}.${name} is already defined`);
    entries.push({ name, own: false, hook });
  }
  for (const { name, hook } of entries) target[name] = hook;
  return () => {
    const replaced = [];
    for (const { name, original, own, hook } of entries.toReversed()) {
      if (target[name] !== hook) replaced.push(name);
      else if (own) target[name] = original;
      else delete target[name];
    }
    if (replaced.length) throw new Error(`${label}.${replaced.join(", ")} replaced by another patch; left in place`);
  };
}

export function disposeAll(owner, disposers) {
  const errors = [];
  for (const dispose of disposers) {
    try {
      dispose();
    } catch (error) {
      errors.push(error);
    }
  }
  if (errors.length === 1) throw errors[0];
  if (errors.length) throw new AggregateError(errors, `${owner}: ${errors.map((error) => error.message).join("; ")}`);
}
