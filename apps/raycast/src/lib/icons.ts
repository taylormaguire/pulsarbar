import { Color, type Image } from "@raycast/api";
import { PROVIDER_META } from "./format";
import type { ProviderId } from "./types";

export function providerIcon(provider: ProviderId): Image.ImageLike {
  const source = PROVIDER_META[provider].icon;
  if (provider === "codex" || provider === "grok") {
    return { source, tintColor: Color.PrimaryText };
  }
  return { source };
}
