import { LaunchType, getApplications, launchCommand, open, showInFinder, showToast, Toast } from "@raycast/api";
import fs from "node:fs/promises";
import { isSafeLocalFolderPath } from "./path-safety";

export async function openPulsarbarDashboard(): Promise<void> {
  try {
    await launchCommand({ name: "dashboard", type: LaunchType.UserInitiated });
  } catch {
    await openPulsarbarApp();
  }
}

export async function openPulsarbarApp(): Promise<void> {
  try {
    const apps = await getApplications();
    const match = apps.find(
      (a) =>
        a.bundleId === "com.taylor.aibar" ||
        a.bundleId === "com.taylor.aibar.desktop" ||
        a.name.toLowerCase() === "pulsarbar",
    );
    if (match) {
      await open(match.path);
      return;
    }
  } catch {
    // Fall through to common macOS /Applications path check.
  }

  if (process.platform === "darwin") {
    const appPath = "/Applications/PULSARBAR.app";
    try {
      await fs.access(appPath);
      await open(appPath);
      return;
    } catch {
      // Not installed in /Applications yet.
    }
  }

  await showToast({
    style: Toast.Style.Failure,
    title: "PULSARBAR app not found",
    message: "Install PULSARBAR.app in /Applications to launch it from Raycast.",
  });
}

export async function openSafeLocalFolder(targetPath: string | undefined): Promise<void> {
  if (!isSafeLocalFolderPath(targetPath)) {
    await showToast({
      style: Toast.Style.Failure,
      title: "Blocked unsafe folder path",
    });
    return;
  }
  try {
    const st = await fs.lstat(targetPath);
    if (!st.isDirectory() || st.isSymbolicLink()) return;
    if (process.platform !== "win32" && typeof process.getuid === "function" && st.uid !== process.getuid()) {
      return;
    }
    // Reveal in Finder instead of executing the path via LaunchServices `open`.
    await showInFinder(targetPath);
  } catch {
    await showToast({
      style: Toast.Style.Failure,
      title: "Repository folder unavailable",
    });
  }
}
