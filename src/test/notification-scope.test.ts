import { describe, expect, it } from "vitest";
import { notificationVisible } from "../lib/notification-scope";
import { customerError, customerBooking } from "../../supabase/functions/_shared/customer-errors";

describe("admin-only wallet alerts", () => {
  const wallet = { type: "staff", title: "RayProp wallet is low", link: "/admin/health" };
  it("never shows wallet alerts in the customer bell or push notifications", () => {
    expect(notificationVisible(wallet, "guest")).toBe(false);
    expect([wallet].filter(n => notificationVisible(n, "guest")).length).toBe(0);
  });
  it("shows wallet alerts in the admin area", () => {
    expect(notificationVisible(wallet, "staff")).toBe(true);
  });
  it("hides legacy admin alerts even before backfill", () => {
    expect(notificationVisible({ ...wallet, type: "support" }, "guest")).toBe(false);
    expect(notificationVisible({ type: "admin", body: "Insufficient wallet balance" }, "guest")).toBe(false);
  });
  it("keeps customer booking notifications visible", () => {
    expect(notificationVisible({ type: "booking", link: "/trips/123" }, "guest")).toBe(true);
    expect(notificationVisible({ type: "booking", link: "/trips/123" }, "staff")).toBe(false);
  });
  it.each(["RayProp wallet is low", "Insufficient funds", "Balance too low"])("redacts funding error: %s", message => {
    expect(customerError(message)).toBe("We couldn't complete this request. Please try again shortly or contact support.");
  });
  it("redacts provider funding codes without hiding date conflicts", () => {
    expect(customerError("Payment failed", "INSUFFICIENT_BALANCE")).not.toBe("Payment failed");
    expect(customerError("Those dates were just taken.")).toBe("Those dates were just taken.");
  });
  it("keeps paid bookings while removing internal failure details", () => {
    expect(customerBooking({ id: "paid-123", status: "needs_attention", attention_reason: "Wallet low" })).toEqual({ id: "paid-123", status: "needs_attention", attention_reason: null });
  });
});