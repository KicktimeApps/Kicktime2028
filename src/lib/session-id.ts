/**
 * Zufallsnummer für Fehler- und Ausfall-Meldungen. Sie steht nur im
 * Arbeitsspeicher und gilt bis zum Schließen der App – der Server kann damit
 * doppelte Meldungen erkennen, aber kein Gerät wiedererkennen. Bewusst nicht die
 * Geräte-ID (`device-id.ts`): die ist zugleich der geheime Code zum Handywechsel.
 */
let id: string | null = null;

export function getSessionId(): string {
  if (id) return id;
  try {
    id = crypto.randomUUID();
  } catch {
    id = "xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx".replace(/x/g, () =>
      ((Math.random() * 16) | 0).toString(16),
    );
  }
  return id;
}
