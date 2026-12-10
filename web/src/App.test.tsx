import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { ConfigNotice } from './App';

describe('missing public backend configuration', () => {
  it('explains how to connect Supabase without exposing a secret key', () => {
    render(<ConfigNotice />);
    expect(screen.getByRole('heading', { name: 'Falta conectar el backend' })).toBeInTheDocument();
    expect(screen.getByText('VITE_SUPABASE_URL')).toBeInTheDocument();
    expect(screen.getByText('VITE_SUPABASE_ANON_KEY')).toBeInTheDocument();
    expect(screen.getByText(/No uses una clave/)).toHaveTextContent('service_role');
  });
});
