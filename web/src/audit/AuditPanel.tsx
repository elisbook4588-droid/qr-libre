import type { AuditEvent } from '../finance';

type Props = {
  events: AuditEvent[];
  canLoadMore: boolean;
  loading: boolean;
  onLoadMore: () => void;
};

export function AuditPanel({ events, canLoadMore, loading, onLoadMore }: Props) {
  return <section className="panel page-panel" aria-busy={loading}>
    <div className="panel-title"><div><h2>Historial de auditoría</h2><p>Vista de solo lectura. Muestra quién ejecutó una acción, cuándo y sobre qué registro; no incluye secretos ni importes.</p></div></div>
    {events.length ? <div className="list">{events.map((event) => <article className="list-row" key={event.event_id}><div className="row-main"><strong>{event.action}</strong><small>{new Date(event.created_at).toLocaleString('es-CO')} · Actor {event.actor_id}</small><small>Registro {event.entity_id} · Evento {event.event_id}</small></div></article>)}</div> : <div className="empty"><span className="empty-mark" aria-hidden="true">—</span><p>{loading ? 'Cargando historial…' : 'Todavía no hay eventos de auditoría para este espacio.'}</p></div>}
    {canLoadMore && <button className="button secondary" disabled={loading} onClick={onLoadMore}>Cargar eventos anteriores</button>}
  </section>;
}
