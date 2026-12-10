import { describe, expect, it } from 'vitest';
import { parseInvitationCode } from './invitationCode';

describe('parseInvitationCode', () => {
  it('accepts the issued invitation id and 96-character token', () => {
    expect(parseInvitationCode(`${'11111111-1111-4111-8111-111111111111'}.${'a'.repeat(96)}`)).toEqual({
      invitationId: '11111111-1111-4111-8111-111111111111',
      token: 'a'.repeat(96),
    });
  });

  it.each(['', 'id.token', `${'11111111-1111-4111-8111-111111111111'}.short`, `${'11111111-1111-4111-8111-111111111111'}.${'a'.repeat(96)}.extra`])('rejects malformed input %s', (value) => {
    expect(parseInvitationCode(value)).toBeNull();
  });
});
