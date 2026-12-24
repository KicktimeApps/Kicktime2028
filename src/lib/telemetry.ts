/**
 * Nutzungs-Statistik ohne Kennung (nur mit Backend): Der Server zählt App-Starts je
 * Tag, Geräteart und App-Version hoch – mehr nicht. Es wird nichts auf dem Gerät
 * gespeichert oder ausgelesen, und niemand ist wiederzuerkennen; darum braucht es
 * keine Einwilligung. Bitte nicht um Geräte-ID, Lieblingsteam o. Ä. erweitern.
 *
 * Bots zählen nicht mit: bekannte Crawler/Automatisierung werden über den
 * User-Agent bzw. `navigator.webdriver` aussortiert, und gezählt wird erst,
 * wenn ein Mensch die App bedient (Tippen, Scrollen, Taste) oder sie
 * mindestens 20 Sekunden sichtbar geöffnet hat.
 */
import { getSupabase } from "@/services/supabase";
import { useAppStore } from "@/store/app-store";
import { APP_VERSION } from "./version";

const HUMAN_DELAY = 20_000;
const BOT_UA =
  /(bot|crawl|spider|slurp|preview|headless|lighthouse|pingdom|uptime|monitor|facebookexternalhit|whatsapp|telegram|discord|curl|wget|python|axios|node-fetch|go-http|java\/|phantom|selenium|puppeteer|playwright)/i;

let human = false;
let waiting: Promise<void> | null = null;
let counted = false;

export function isLikelyBot(ua: string, webdriver: boolean): boolean {
  return webdriver || BOT_UA.test(ua);
}

/** Wartet auf das erste Zeichen eines echten Menschen. */
function humanPresence(): Promise<void> {
  if (human) return Promise.resolve();
  if (waiting) return waiting;
  waiting = new Promise<void>((resolve) => {
    const events = ["pointerdown", "keydown", "touchstart", "scroll", "wheel"] as const;
    let timer = 0;
    const done = () => {
      human = true;
      events.forEach((e) => window.removeEventListener(e, done, true));
      document.removeEventListener("visibilitychange", onVisibility);
      window.clearTimeout(timer);
      resolve();
    };
    // 20 Sekunden am Stück sichtbar zählen auch (Lesen ohne zu tippen).
    const arm = () => {
      window.clearTimeout(timer);
      if (document.visibilityState === "visible") timer = window.setTimeout(done, HUMAN_DELAY);
    };
    const onVisibility = () => arm();
    events.forEach((e) => window.addEventListener(e, done, { capture: true, passive: true }));
    document.addEventListener("visibilitychange", onVisibility);
    arm();
  });
  return waiting;
}

/** Nur die grobe Geräteart. */
export function platformOf(ua: string): "ios" | "android" | "desktop" | "other" {
  if (/iPhone|iPad|iPod/.test(ua)) return "ios";
  if (/Android/.test(ua)) return "android";
  if (/Windows|Macintosh|Linux|CrOS/.test(ua)) return "desktop";
  return "other";
}

/** Zählt diesen App-Start – einmal je Öffnen. */
export async function countStart(): Promise<void> {
  if (counted || typeof navigator === "undefined") return;
  counted = true;
  if (isLikelyBot(navigator.userAgent, navigator.webdriver === true)) return;
  if (navigator.doNotTrack === "1") return;
  await humanPresence();
  if (useAppStore.getState().demo.enabled) return;
  try {
    const sb = await getSupabase();
    // Ohne SQL-Update „Statistik ohne Kennung“ gibt es einen Fehler – dann eben nicht zählen.
    await sb?.rpc("kt_count_start", {
      p_platform: platformOf(navigator.userAgent),
      p_version: APP_VERSION,
    });
  } catch {
    /* Statistik ist unkritisch */
  }
}
