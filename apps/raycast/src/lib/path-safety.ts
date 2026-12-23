import path from "node:path";

const BLOCKED_BUNDLE_EXTENSIONS = new Set([
  ".app",
  ".appex",
  ".pkg",
  ".mpkg",
  ".workflow",
  ".prefpane",
  ".action",
  ".command",
  ".scptd",
  ".plugin",
  ".bundle",
  ".framework",
  ".kext",
  ".dmg",
  ".iso",
]);

/**
 * Pure path validation before revealing a local repository folder.
 * Rejects relative paths, UNC network shares (`\\server\share` / `//server/share`),
 * control characters, and macOS executable bundle directories on the target or any ancestor.
 */
export function isSafeLocalFolderPath(targetPath: string | undefined): targetPath is string {
  if (!targetPath || typeof targetPath !== "string") return false;
  if (targetPath.length > 4096) return false;
  // Reject NUL and ASCII control characters.
  for (let i = 0; i < targetPath.length; i++) {
    const code = targetPath.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) return false;
  }
  // Reject UNC / network share prefixes on all platforms.
  if (targetPath.startsWith("\\\\") || targetPath.startsWith("//")) return false;
  if (!path.isAbsolute(targetPath)) return false;

  const normalized = path.normalize(targetPath);
  const parts = normalized.split(/[\\/]+/).filter(Boolean);
  for (const part of parts) {
    if (part === "..") return false;
    const dot = part.lastIndexOf(".");
    if (dot > 0) {
      const ext = part.slice(dot).toLowerCase();
      if (BLOCKED_BUNDLE_EXTENSIONS.has(ext)) return false;
    }
  }
  return true;
}
