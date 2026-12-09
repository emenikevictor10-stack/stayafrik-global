export type NotificationScope = "guest" | "staff";
type Alert = { type?: string; link?: string | null; title?: string; body?: string | null };

export const isStaffNotification = (n: Alert): boolean =>
  n.type === "staff" || n.type === "admin" || /^\/admin(?:\/|\?|$)/.test(n.link || "") ||
  /rayprop.*wallet|wallet.*(?:low|insufficient)/i.test(`${n.title || ""} ${n.body || ""}`);

export const notificationVisible = (n: Alert, scope: NotificationScope): boolean =>
  isStaffNotification(n) === (scope === "staff");