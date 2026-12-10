import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { PasswordRecovery } from './PasswordRecovery';

describe('password recovery', () => {
  it('requests a reset for the submitted email', () => {
    const onRequest = vi.fn();
    render(<PasswordRecovery mode="request" onRequest={onRequest} onUpdate={vi.fn()} onBack={vi.fn()} />);
    fireEvent.change(screen.getByLabelText('Correo electrónico'), { target: { value: 'owner@example.com' } });
    fireEvent.click(screen.getByRole('button', { name: 'Enviar enlace' }));
    expect(onRequest).toHaveBeenCalledWith('owner@example.com');
  });

  it('does not update if passwords differ and updates with matching new password', () => {
    const onUpdate = vi.fn();
    render(<PasswordRecovery mode="update" onRequest={vi.fn()} onUpdate={onUpdate} onBack={vi.fn()} />);
    fireEvent.change(screen.getByLabelText('Nueva contraseña'), { target: { value: 'new-secret-123' } });
    fireEvent.change(screen.getByLabelText('Repetí la contraseña'), { target: { value: 'different-secret' } });
    fireEvent.click(screen.getByRole('button', { name: 'Guardar contraseña' }));
    expect(screen.getByRole('alert')).toHaveTextContent('Las contraseñas no coinciden.');
    expect(onUpdate).not.toHaveBeenCalled();

    fireEvent.change(screen.getByLabelText('Repetí la contraseña'), { target: { value: 'new-secret-123' } });
    fireEvent.click(screen.getByRole('button', { name: 'Guardar contraseña' }));
    expect(onUpdate).toHaveBeenCalledWith('new-secret-123');
  });
});
