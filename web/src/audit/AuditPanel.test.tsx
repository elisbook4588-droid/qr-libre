import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { AuditPanel } from './AuditPanel';

const event = {
  event_id: '11', actor_id: '00000000-0000-4000-8000-000000000001',
  action: 'payment.manual_recorded', entity_id: '00000000-0000-4000-8000-000000000002',
  created_at: '2026-12-08T12:00:00.000Z',
};

describe('AuditPanel', () => {
  it('shows an immutable event summary without mutation controls', () => {
    render(<AuditPanel events={[event]} canLoadMore={false} loading={false} onLoadMore={vi.fn()} />);
    expect(screen.getByRole('heading', { name: 'Historial de auditoría' })).toBeInTheDocument();
    expect(screen.getByText('payment.manual_recorded')).toBeInTheDocument();
    expect(screen.getByText(/Actor 00000000/)).toBeInTheDocument();
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
    expect(screen.queryByRole('form')).not.toBeInTheDocument();
  });

  it('paginates older events only when requested', () => {
    const onLoadMore = vi.fn();
    render(<AuditPanel events={[]} canLoadMore loading={false} onLoadMore={onLoadMore} />);
    fireEvent.click(screen.getByRole('button', { name: 'Cargar eventos anteriores' }));
    expect(onLoadMore).toHaveBeenCalledOnce();
  });
});
