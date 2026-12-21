// 极轻量事件总线与延迟绑定能力桥（零依赖）
// 用于 L1~L3 单向解耦与平级视图间通信，消除静态循环 import。

const listeners = new Map();
const providers = new Map();

/** 订阅事件，返回取消订阅函数 */
export function on(event, handler) {
  let set = listeners.get(event);
  if (!set) {
    set = new Set();
    listeners.set(event, set);
  }
  set.add(handler);
  return () => off(event, handler);
}

/** 取消订阅事件 */
export function off(event, handler) {
  listeners.get(event)?.delete(handler);
}

/** 同步广播事件给全部订阅方 */
export function emit(event, detail) {
  const set = listeners.get(event);
  if (!set || !set.size) return;
  for (const fn of [...set]) fn(detail);
}

/** 批量注册命名能力（供平级或低层模块解耦调用） */
export function provideAll(map) {
  for (const [name, fn] of Object.entries(map)) providers.set(name, fn);
}

/** 调用已注册的命名能力；未注册时安全返回 undefined */
export function call(name, ...args) {
  const fn = providers.get(name);
  return typeof fn === 'function' ? fn(...args) : undefined;
}
