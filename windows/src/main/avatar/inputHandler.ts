import { StateMachine } from "../core/stateMachine";
import { isWin } from "../core/paths";
import { diag } from "../core/diag";
import { startKeyHook } from "./keyHook";

/// Port of InputHandler.swift: a global key-down hook that makes Nikxel type
/// along with the user. The Mac needed an Accessibility grant and a CGEvent
/// tap; Windows needs neither, a low-level keyboard hook just works (keyHook.ts,
/// in its own process so it never adds to Nikxel's load or the mouse's).
///
/// The hook only sees that a key went down, never which one: nothing is
/// logged or kept. Left presses and releases go to the avatar too, so it can
/// still be picked up when Windows doesn't deliver a click to its window.
export class InputHandler {
  private stop: (() => void) | null = null;

  constructor(private readonly stateMachine: StateMachine, private readonly onKeystroke: () => void,
              private readonly mouse: { down(): void; up(): void }) {}

  startMonitoring(): void {
    if (this.stop || !isWin) return;
    this.stop = startKeyHook(ev => {
      if (ev === "k") { this.stateMachine.triggerTyping(); this.onKeystroke(); }
      else if (ev === "d") this.mouse.down();
      else this.mouse.up();
    });
    if (this.stop) diag("input", "keyboard hook started");
  }

  stopMonitoring(): void {
    const s = this.stop;
    this.stop = null;
    s?.();
  }
}
