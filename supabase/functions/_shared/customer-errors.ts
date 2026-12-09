/** Internal funding details must never be returned to customers. */
export const isInternalFundingError = (message: string, code = ""): boolean =>
  /wallet|insufficient[\s_-]*(?:balance|funds)|low[\s_-]*(?:balance|funds)|balance[\s_-]*(?:too[\s_-]*)?low/i.test(`${code} ${message}`);

export const customerError = (message: string, code = ""): string =>
  isInternalFundingError(message, code) ? "We couldn't complete this request. Please try again shortly or contact support." : message;

export const customerBooking = <T extends { attention_reason?: string | null }>(booking: T | null): T | null =>
  booking ? { ...booking, attention_reason: null } : null;