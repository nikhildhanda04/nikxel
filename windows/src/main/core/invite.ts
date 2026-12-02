/// The invite token in a nikxel://join?token=… argument (what an invite link's page opens), or null.
export function inviteToken(argv: string[]): string | null {
  for (const a of argv) {
    const m = /^nikxel:\/\/join\/?\?(?:.*&)?token=([0-9a-f]{16,128})(?:&|$)/i.exec(a);
    if (m) return m[1].toLowerCase();
  }
  return null;
}
