import { useEffect, useState, type FormEvent } from 'react';

type WorkspaceRole = 'admin' | 'cashier' | 'seller' | 'verifier' | 'accountant' | 'collector' | 'announcer';
type Member = { user_id: string; email: string; role: string; active: boolean; joined_at: string | null };
type Invitation = { invitation_id: string; email: string; role: string; created_at: string; expires_at: string; created_by: string };
type CreatedInvitation = { invitation_id: string; invitation_token: string; expires_at: string };
export type AccessRpc = (name: string, args?: Record<string, unknown>) => Promise<unknown>;
const callRpc = async <T,>(rpc: AccessRpc, name: string, args?: Record<string, unknown>): Promise<T> => await rpc(name, args) as T;

const roles: { value: WorkspaceRole; label: string }[] = [
  { value: 'admin', label: 'Administrador' },
  { value: 'cashier', label: 'Caja' },
  { value: 'seller', label: 'Vendedor' },
  { value: 'verifier', label: 'Verificador' },
  { value: 'accountant', label: 'Contador' },
  { value: 'collector', label: 'Cobrador' },
  { value: 'announcer', label: 'Anunciador' },
];

const roleLabel = (role: string) => roles.find((item) => item.value === role)?.label ?? role;
const dateLabel = (value: string | null) => value ? new Date(value).toLocaleString('es-CO') : 'Sin fecha registrada';
const requireRows = <T,>(value: unknown): T[] => {
  if (!Array.isArray(value)) throw new Error('INVALID_DIRECTORY_RESPONSE');
  return value as T[];
};

export function WorkspaceAccessPanel({ workspaceId, actorRole = 'owner', rpc }: { workspaceId: string; actorRole?: string; rpc: AccessRpc }) {
  const [members, setMembers] = useState<Member[]>([]);
  const [invitations, setInvitations] = useState<Invitation[]>([]);
  const [email, setEmail] = useState('');
  const [inviteRole, setInviteRole] = useState<WorkspaceRole>('cashier');
  const [memberRoles, setMemberRoles] = useState<Record<string, WorkspaceRole>>({});
  const [createdInvitation, setCreatedInvitation] = useState<{ id: string; token: string } | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const availableRoles = actorRole === 'owner' ? roles : roles.filter((role) => role.value !== 'admin');

  async function loadDirectory() {
    const [memberRows, invitationRows] = await Promise.all([
      callRpc<unknown>(rpc, 'envax_list_members', { p_workspace: workspaceId }),
      callRpc<unknown>(rpc, 'envax_list_invitations', { p_workspace: workspaceId }),
    ]);
    const nextMembers = requireRows<Member>(memberRows);
    const nextInvitations = requireRows<Invitation>(invitationRows);
    setMembers(nextMembers);
    setInvitations(nextInvitations);
  }

  useEffect(() => {
    let active = true;
    setMembers([]);
    setInvitations([]);
    setCreatedInvitation(null);
    setError('');
    setLoading(true);
    Promise.all([
      callRpc<unknown>(rpc, 'envax_list_members', { p_workspace: workspaceId }),
      callRpc<unknown>(rpc, 'envax_list_invitations', { p_workspace: workspaceId }),
    ]).then(([memberRows, invitationRows]) => {
      const nextMembers = requireRows<Member>(memberRows);
      const nextInvitations = requireRows<Invitation>(invitationRows);
      if (active) { setMembers(nextMembers); setInvitations(nextInvitations); }
    }).catch(() => {
      if (active) setError('No se pudo cargar la administración de acceso. Volvé a intentar.');
    }).finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, [workspaceId, rpc]);

  async function perform(action: () => Promise<void>, successMessage: string) {
    setError('');
    setNotice('');
    setLoading(true);
    try {
      await action();
      await loadDirectory();
      setNotice(successMessage);
    } catch {
      setError('No se pudo completar la acción de acceso. Revisá tus permisos e intentá de nuevo.');
    } finally {
      setLoading(false);
    }
  }

  async function createInvitation(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError('');
    setNotice('');
    setCreatedInvitation(null);
    setLoading(true);
    try {
      const result = await callRpc<CreatedInvitation[]>(rpc, 'envax_create_invitation', {
        p_workspace: workspaceId,
        p_email: email.trim(),
        p_role: inviteRole,
        p_valid_for: '7 days',
      });
      const created = result[0];
      if (!created?.invitation_token) throw new Error('INVITATION_TOKEN_MISSING');
      setCreatedInvitation({ id: created.invitation_id, token: created.invitation_token });
      setEmail('');
      await loadDirectory();
      setNotice('Invitación creada. Copiá el token ahora; no se volverá a mostrar.');
    } catch {
      setError('No se pudo crear la invitación. Revisá el correo, tus permisos e intentá de nuevo.');
    } finally {
      setLoading(false);
    }
  }

  function confirmAction(message: string) {
    return typeof window !== 'undefined' && window.confirm(message);
  }

  return <section className="panel page-panel" aria-busy={loading}>
    <div className="panel-title"><div><h2>Administración de acceso</h2><p>Gestioná quién puede entrar a este espacio y qué rol tiene.</p></div></div>
    {loading && <p role="status" aria-live="polite">Cargando acceso…</p>}
    {error && <div className="alert error" role="alert">{error}</div>}
    {notice && <div className="alert success" role="status">{notice}</div>}

    <section aria-labelledby="invite-heading">
      <h3 id="invite-heading">Invitar a una persona</h3>
      <form className="inline-form" onSubmit={createInvitation}>
        <label>Correo de invitación<input type="email" required maxLength={254} value={email} onChange={(event) => setEmail(event.target.value)} /></label>
        <label>Rol de invitación<select value={inviteRole} onChange={(event) => setInviteRole(event.target.value as WorkspaceRole)}>{availableRoles.map((role) => <option key={role.value} value={role.value}>{role.label}</option>)}</select></label>
        <button className="button primary" disabled={loading}>Crear invitación</button>
      </form>
      <p className="form-note">La invitación vence en 7 días. El token se muestra una sola vez; compartilo únicamente con la persona indicada y por un canal seguro.</p>
      {createdInvitation && <div className="inline-callout" role="alert" aria-live="assertive">
        <strong>Código de invitación — copialo ahora</strong>
        <p>El código completo solo se muestra una vez. Incluye el identificador y el token secreto; compartilo únicamente con la persona indicada y por un canal seguro.</p>
        <code>{createdInvitation.id}.{createdInvitation.token}</code>
        <button type="button" className="button quiet" onClick={() => { setCreatedInvitation(null); setNotice(''); }}>Cerrar y borrar código</button>
      </div>}
    </section>

    <section aria-labelledby="members-heading">
      <div className="panel-title"><div><h3 id="members-heading">Miembros</h3><p>Personas con acceso activo o revocado.</p></div></div>
      {members.length === 0 && !loading ? <p className="empty">No hay miembros para mostrar.</p> : <div className="list">{members.map((member) => <div className="list-row" data-testid="member-row" key={member.user_id}>
        <div className="row-main"><strong>{member.email}</strong><small>{roleLabel(member.role)} · Se unió {dateLabel(member.joined_at)} · {member.active ? 'Activo' : 'Acceso revocado'}</small></div>
        {member.active && member.role !== 'owner' && !(actorRole === 'admin' && member.role === 'admin') && <div className="row-end">
          <label>Rol para {member.email}<select value={memberRoles[member.user_id] ?? member.role as WorkspaceRole} disabled={loading} onChange={(event) => setMemberRoles((current) => ({ ...current, [member.user_id]: event.target.value as WorkspaceRole }))}>{availableRoles.map((role) => <option key={role.value} value={role.value}>{role.label}</option>)}</select></label>
          <button type="button" className="button secondary" disabled={loading || (memberRoles[member.user_id] ?? member.role) === member.role} onClick={() => {
            const role = memberRoles[member.user_id] ?? member.role;
            if (confirmAction(`¿Cambiar el rol de ${member.email} a ${roleLabel(role)}?`)) void perform(async () => {
              await rpc('envax_change_member_role', { p_workspace: workspaceId, p_user: member.user_id, p_role: role });
              setMemberRoles((current) => { const next = { ...current }; delete next[member.user_id]; return next; });
            }, 'Rol actualizado.');
          }}>Cambiar rol de {member.email}</button>
          <button type="button" className="button quiet" disabled={loading} onClick={() => {
            if (confirmAction(`¿Revocar el acceso de ${member.email}? Esta acción no se puede deshacer desde acá.`)) void perform(async () => {
              await rpc('envax_revoke_member', { p_workspace: workspaceId, p_user: member.user_id });
            }, 'Acceso revocado.');
          }}>Revocar acceso de {member.email}</button>
        </div>}
      </div>)}</div>}
    </section>

    <section aria-labelledby="invitations-heading">
      <div className="panel-title"><div><h3 id="invitations-heading">Invitaciones</h3><p>Invitaciones abiertas y vencidas. Los tokens no se incluyen en este listado.</p></div></div>
      {invitations.length === 0 && !loading ? <p className="empty">No hay invitaciones abiertas o vencidas.</p> : <div className="list">{invitations.map((invitation) => {
        const expired = new Date(invitation.expires_at).getTime() <= Date.now();
        return <div className="list-row" key={invitation.invitation_id}>
          <div className="row-main"><strong>{invitation.email}</strong><small>{roleLabel(invitation.role)} · Creada {dateLabel(invitation.created_at)} · Vence {dateLabel(invitation.expires_at)}</small></div>
          <div className="row-end"><span className={`status-pill${expired ? '' : ' paid'}`}>{expired ? 'Expirada' : 'Abierta'}</span>{!expired && !(actorRole === 'admin' && invitation.role === 'admin') && <button type="button" className="button quiet" disabled={loading} onClick={() => {
            if (confirmAction(`¿Revocar la invitación para ${invitation.email}?`)) void perform(async () => {
              await rpc('envax_revoke_invitation', { p_workspace: workspaceId, p_invitation: invitation.invitation_id });
            }, 'Invitación revocada.');
          }}>Revocar invitación de {invitation.email}</button>}</div>
        </div>;
      })}</div>}
    </section>
  </section>;
}
