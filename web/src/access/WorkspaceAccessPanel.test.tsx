import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { WorkspaceAccessPanel, type AccessRpc } from './WorkspaceAccessPanel';

const members = [
  { user_id: 'owner-1', email: 'owner@example.com', role: 'owner', active: true, joined_at: null },
  { user_id: 'member-1', email: 'person@example.com', role: 'cashier', active: true, joined_at: '2026-12-02T10:00:00Z' },
];
const invitations = [
  { invitation_id: 'invite-1', email: 'pending@example.com', role: 'seller', created_at: '2026-12-03T10:00:00Z', expires_at: '2026-12-30T10:00:00Z', created_by: 'owner-1' },
  { invitation_id: 'invite-2', email: 'old@example.com', role: 'cashier', created_at: '2026-11-01T10:00:00Z', expires_at: '2026-11-08T10:00:00Z', created_by: 'owner-1' },
];

afterEach(() => { cleanup(); vi.restoreAllMocks(); });

describe('WorkspaceAccessPanel', () => {
  it('loads member and invitation directories without showing any invitation token', async () => {
    const rpc = vi.fn<AccessRpc>()
      .mockResolvedValueOnce(members)
      .mockResolvedValueOnce(invitations);
    render(<WorkspaceAccessPanel workspaceId="workspace-1" rpc={rpc} />);

    expect(await screen.findByText('person@example.com')).toBeInTheDocument();
    expect(screen.getByText('pending@example.com')).toBeInTheDocument();
    expect(screen.getByText(/Sin fecha registrada/)).toBeInTheDocument();
    expect(screen.getByText('Expirada')).toBeInTheDocument();
    expect(screen.queryByText(/invitation_token|secret-token/)).not.toBeInTheDocument();
    expect(rpc).toHaveBeenNthCalledWith(1, 'envax_list_members', { p_workspace: 'workspace-1' });
    expect(rpc).toHaveBeenNthCalledWith(2, 'envax_list_invitations', { p_workspace: 'workspace-1' });
  });

  it('creates a seven-day invitation and shows its complete code only once', async () => {
    const rpc = vi.fn<AccessRpc>()
      .mockResolvedValueOnce([])
      .mockResolvedValueOnce([])
      .mockResolvedValueOnce([{ invitation_id: 'new-invite', invitation_token: 'secret-token', expires_at: '2026-12-15T10:00:00Z' }])
      .mockResolvedValueOnce([])
      .mockResolvedValueOnce([]);
    render(<WorkspaceAccessPanel workspaceId="workspace-1" rpc={rpc} />);
    fireEvent.change(await screen.findByLabelText('Correo de invitación'), { target: { value: 'new@example.com' } });
    fireEvent.change(screen.getByLabelText('Rol de invitación'), { target: { value: 'seller' } });
    fireEvent.click(screen.getByRole('button', { name: 'Crear invitación' }));

    expect(await screen.findByText('new-invite.secret-token')).toBeInTheDocument();
    expect(screen.getByRole('alert')).toHaveTextContent(/compartilo únicamente con la persona indicada y por un canal seguro/i);
    expect(rpc).toHaveBeenCalledWith('envax_create_invitation', {
      p_workspace: 'workspace-1', p_email: 'new@example.com', p_role: 'seller', p_valid_for: '7 days',
    });
    fireEvent.click(screen.getByRole('button', { name: 'Cerrar y borrar código' }));
    expect(screen.queryByText('new-invite.secret-token')).not.toBeInTheDocument();
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
  });

  it('requires confirmation before changing a role or revoking membership/invitation', async () => {
    const confirm = vi.spyOn(window, 'confirm').mockReturnValue(true);
    const rpc = vi.fn<AccessRpc>(async (name) => name === 'envax_list_members' ? members : name === 'envax_list_invitations' ? invitations : undefined);
    render(<WorkspaceAccessPanel workspaceId="workspace-1" rpc={rpc} />);

    const memberRow = await screen.findByText('person@example.com').then((node) => node.closest('[data-testid="member-row"]'));
    expect(memberRow).not.toBeNull();
    fireEvent.change(within(memberRow as HTMLElement).getByLabelText('Rol para person@example.com'), { target: { value: 'accountant' } });
    fireEvent.click(within(memberRow as HTMLElement).getByRole('button', { name: 'Cambiar rol de person@example.com' }));
    expect(confirm).toHaveBeenCalled();
    await waitFor(() => expect(rpc).toHaveBeenCalledWith('envax_change_member_role', {
      p_workspace: 'workspace-1', p_user: 'member-1', p_role: 'accountant',
    }));

    fireEvent.click(within(memberRow as HTMLElement).getByRole('button', { name: 'Revocar acceso de person@example.com' }));
    await waitFor(() => expect(rpc).toHaveBeenCalledWith('envax_revoke_member', { p_workspace: 'workspace-1', p_user: 'member-1' }));
    fireEvent.click(screen.getByRole('button', { name: 'Revocar invitación de pending@example.com' }));
    await waitFor(() => expect(rpc).toHaveBeenCalledWith('envax_revoke_invitation', { p_workspace: 'workspace-1', p_invitation: 'invite-1' }));
  });

  it('does not mutate access when confirmation is declined', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(false);
    const rpc = vi.fn<AccessRpc>().mockResolvedValueOnce(members).mockResolvedValueOnce(invitations);
    render(<WorkspaceAccessPanel workspaceId="workspace-1" rpc={rpc} />);
    const memberRow = await screen.findByText('person@example.com').then((node) => node.closest('[data-testid="member-row"]')) as HTMLElement;
    fireEvent.click(within(memberRow).getByRole('button', { name: 'Revocar acceso de person@example.com' }));
    expect(rpc).toHaveBeenCalledTimes(2);
  });

  it('does not offer admin management powers to workspace admins', async () => {
    const adminMembers = [
      ...members,
      { user_id: 'admin-2', email: 'other-admin@example.com', role: 'admin', active: true, joined_at: '2026-12-02T10:00:00Z' },
    ];
    const rpc = vi.fn<AccessRpc>(async (name) => name === 'envax_list_members' ? adminMembers : name === 'envax_list_invitations' ? invitations : undefined);
    render(<WorkspaceAccessPanel workspaceId="workspace-1" actorRole="admin" rpc={rpc} />);

    expect(await screen.findByText('other-admin@example.com')).toBeInTheDocument();
    expect(within(screen.getByLabelText('Rol de invitación')).queryByRole('option', { name: 'Administrador' })).not.toBeInTheDocument();
    const memberRow = screen.getAllByTestId('member-row').find((row) => row.textContent?.includes('other-admin@example.com'));
    expect(memberRow).toBeDefined();
    expect(within(memberRow as HTMLElement).queryByRole('button', { name: /Revocar acceso/ })).not.toBeInTheDocument();
  });
});
