export function displayName(metadata: unknown, email: string | null | undefined): string {
  if (metadata && typeof metadata === 'object' && 'full_name' in metadata) {
    const name = String((metadata as { full_name: unknown }).full_name ?? '').trim();
    if (name) return name;
  }
  const prefix = email?.split('@')[0]?.trim();
  return prefix || 'bienvenido';
}
