import { describe, expect, it } from 'vitest';
import { displayName } from './profile';

describe('profile display name', () => {
  it('prefers a non-empty profile name and safely falls back to the email prefix', () => {
    expect(displayName({ full_name: ' Ana Pérez ' }, 'ana@example.com')).toBe('Ana Pérez');
    expect(displayName({ full_name: '   ' }, 'cashier@example.com')).toBe('cashier');
    expect(displayName({}, null)).toBe('bienvenido');
  });
});
