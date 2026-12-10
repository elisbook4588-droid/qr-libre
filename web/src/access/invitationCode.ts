const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const TOKEN = /^[0-9a-f]{96}$/i;

export function parseInvitationCode(value: string): { invitationId: string; token: string } | null {
  const separator = value.indexOf('.');
  if (separator < 0 || value.indexOf('.', separator + 1) >= 0) return null;
  const invitationId = value.slice(0, separator).trim();
  const token = value.slice(separator + 1).trim();
  if (!UUID.test(invitationId) || !TOKEN.test(token)) return null;
  return { invitationId, token };
}
