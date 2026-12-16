export const APP_STORE_APP_ID = "6844405353";
export const APP_STORE_URL = `https://apps.apple.com/app/id${APP_STORE_APP_ID}`;
export const APP_STORE_PRELAUNCH_LABEL = "Coming soon on the App Store";

export function isAppStoreLive(): boolean {
  return process.env.NEXT_PUBLIC_APP_STORE_LIVE !== "false";
}

export function getAppStoreCta(
  liveLabel: string,
  appStoreLive: boolean = isAppStoreLive(),
  fallbackHref: string = "#pricing",
): { href: string; label: string; isExternal: boolean } {
  if (appStoreLive) {
    return {
      href: APP_STORE_URL,
      label: liveLabel,
      isExternal: true,
    };
  }
  return {
    href: fallbackHref,
    label: APP_STORE_PRELAUNCH_LABEL,
    isExternal: false,
  };
}
