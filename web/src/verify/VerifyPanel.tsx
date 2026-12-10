import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react';
import { formatCurrency, parseWholeAmount, type Account } from '../finance';

type Rpc = <T,>(name: string, args?: Record<string, unknown>) => Promise<T>;
type Receiver = { account_id: string; label: string; provider: string; device_id: string | null; active: boolean };
type Claim = { claim_id: string; account_id: string; invoice_ref: string; amount_minor: string; created_at: string; status: string; match_count: number | string; suggested_candidate: string | null };
type Registration = { device_id: string; device_token: string };
type DeviceSetup = { url: string; anon: string; workspace: string; device: string; token: string };
function uuid() { const bytes = crypto.getRandomValues(new Uint8Array(16)); bytes[6] = (bytes[6] & 15) | 64; bytes[8] = (bytes[8] & 63) | 128; const hex = Array.from(bytes, b => b.toString(16).padStart(2,'0')).join(''); return [hex.slice(0,8),hex.slice(8,12),hex.slice(12,16),hex.slice(16,20),hex.slice(20)].join('-'); }
function token() { return Array.from(crypto.getRandomValues(new Uint8Array(32)), b => b.toString(16).padStart(2, '0')).join(''); }
function photoData(file: File): Promise<string> {
  return new Promise((resolve,reject) => {
    if (!['image/jpeg','image/png'].includes(file.type) || file.size > 2*1024*1024) { reject(new Error('Usa JPG o PNG de máximo 2 MB.')); return; }
    const reader = new FileReader();
    reader.onerror = () => reject(new Error('No se pudo leer la foto.'));
    reader.onload = () => resolve(String(reader.result).split(',')[1]);
    reader.readAsDataURL(file);
  });
}
function status(c: Claim) {
  if(c.status==='confirmed') return 'Confirmado por el responsable';
  if(c.status==='rejected') return 'Rechazado';
  return Number(c.match_count)>1 ? 'Varias coincidencias: revisar' : Number(c.match_count)===1 ? 'Aviso coincidente · pendiente de revisión' : 'Esperando aviso bancario';
}
export function VerifyPanel({workspaceId,role,accounts,rpc}:{workspaceId:string;role:string;accounts:Account[];rpc:Rpc}) {
  const admin = ['owner','admin'].includes(role);
  const reviewer = admin || role==='accountant';
  const [receivers,setReceivers]=useState<Receiver[]>([]);
  const [claims,setClaims]=useState<Claim[]>([]);
  const [busy,setBusy]=useState(false);
  const [message,setMessage]=useState('');
  const [connection,setConnection]=useState('');
  const [setup,setSetup]=useState<DeviceSetup|null>(null);
  const [device,setDevice]=useState('');
  const [photo,setPhoto]=useState<{claim:string;src:string}|null>(null);
  const requestId=useRef(uuid());
  const alive=useRef(true);
  const refresh=useCallback(async()=>{
    try{
      const [r,c]=await Promise.all([rpc<Receiver[]>('envax_verify_receivers',{p_workspace:workspaceId}),rpc<Claim[]>('envax_verify_list',{p_workspace:workspaceId})]);
      if(alive.current){setReceivers(r);setClaims(c);setConnection('Actualizado');}
    }catch{if(alive.current)setConnection('Sin conexión o migración pendiente. No confiar en datos anteriores.');}
  },[rpc,workspaceId]);
  useEffect(()=>{alive.current=true;void refresh();const id=window.setInterval(()=>void refresh(),5000);return()=>{alive.current=false;window.clearInterval(id);};},[refresh]);
  async function action(fn:()=>Promise<void>){setBusy(true);setMessage('');try{await fn();await refresh();}catch(e){const raw=e&&typeof e==='object'&&'message' in e?String(e.message):'';setMessage(raw.includes('DUPLICATE_PHOTO')?'Este comprobante ya fue registrado.':raw.includes('MATCH_NOT_UNIQUE')?'La coincidencia cambió o no es única. Actualiza y revisa.':raw.includes('IDEMPOTENCY_CONFLICT')?'La solicitud anterior contiene otros datos. Consulta el historial antes de reenviar.':raw.includes('Usa JPG')?raw:'No se completó la operación. Revisa los datos, permisos y conexión.');}finally{setBusy(false);}}
  async function register(e:FormEvent<HTMLFormElement>){e.preventDefault();const form=new FormData(e.currentTarget);await action(async()=>{
    const secret=token();const rows=await rpc<Registration[]>('envax_register_device',{p_workspace:workspaceId,p_label:String(form.get('label')),p_token:secret,p_key:uuid()});
    if(!rows[0]||rows[0].device_token!==secret)throw Error('registration');
    setDevice(rows[0].device_id);setSetup({url:String(import.meta.env.VITE_SUPABASE_URL),anon:String(import.meta.env.VITE_SUPABASE_ANON_KEY),workspace:workspaceId,device:rows[0].device_id,token:secret});setMessage('Receptor registrado. Copia el código únicamente al Android del propietario.');
  });}
  async function bind(e:FormEvent<HTMLFormElement>){e.preventDefault();const form=new FormData(e.currentTarget);await action(async()=>{await rpc('envax_verify_bind',{p_workspace:workspaceId,p_account:String(form.get('account')),p_device:device.trim(),p_provider:String(form.get('provider'))});setMessage('Cuenta vinculada.');});}
  async function submit(e:FormEvent<HTMLFormElement>){e.preventDefault();const el=e.currentTarget;const form=new FormData(el);await action(async()=>{
    const amount=parseWholeAmount(String(form.get('amount')));const file=form.get('photo');
    if(!amount||amount<=0n||!(file instanceof File))throw Error('invalid');
    const image=await photoData(file);
    await rpc('envax_verify_submit',{p_workspace:workspaceId,p_id:requestId.current,p_account:String(form.get('account')),p_amount:amount.toString(),p_invoice:String(form.get('invoice')).trim(),p_mime:file.type,p_photo:image});
    requestId.current=uuid();el.reset();setMessage('Comprobante recibido. Buscando aviso bancario.');
  });}
  async function showPhoto(c:Claim){await action(async()=>{const rows=await rpc<{mime:string;photo:string}[]>('envax_verify_photo',{p_workspace:workspaceId,p_claim:c.claim_id});const r=rows[0];if(!r||!['image/jpeg','image/png'].includes(r.mime))throw Error('photo');setPhoto({claim:c.claim_id,src:'data:'+r.mime+';base64,'+r.photo});});}
  async function decide(c:Claim,accept:boolean){if(accept&&!window.confirm('Confirma solamente si comprobaste el ingreso en tu cuenta bancaria. Un aviso no garantiza liquidación. ¿Confirmar recepción?'))return;await action(async()=>{await rpc('envax_verify_decide',{p_workspace:workspaceId,p_claim:c.claim_id,p_candidate:accept?c.suggested_candidate:null,p_accept:accept});setMessage(accept?'Recepción confirmada por el responsable.':'Solicitud rechazada.');});}
  return <section className="panel page-panel"><h2>Validar transferencias</h2><p className="muted">Comprobante del empleado + aviso del Android receptor. No se mueve dinero ni se consulta el saldo bancario.</p>
    <p role="status">{connection}</p>{message&&<p role="status">{message}</p>}
    {admin&&<details><summary>Configurar teléfono receptor</summary><form className="stack-form" onSubmit={register}><label>Nombre del teléfono<input name="label" required maxLength={120}/></label><button className="button primary" disabled={busy}>Crear dispositivo</button></form>
    {setup&&<div><p>Código privado de vinculación. Pégalo en Ajustes → ENVAX Pay receptor. No lo compartas con empleados.</p><textarea aria-label="Código privado" readOnly value={JSON.stringify(setup)} rows={4}/><button className="button secondary" onClick={()=>setSetup(null)}>Ocultar código</button></div>}
    <form className="stack-form" onSubmit={bind}><label>Dispositivo (ID)<input value={device} onChange={e=>setDevice(e.target.value)} required/></label><label>Cuenta<select name="account" required>{accounts.filter(a=>a.active&&['bank','wallet'].includes(a.kind)&&a.currency==='COP').map(a=><option key={a.id} value={a.id}>{a.label}</option>)}</select></label><label>Banco<select name="provider"><option value="nequi">Nequi (patrón implementado)</option><option value="bancolombia">Bancolombia (parser pendiente)</option><option value="daviplata">Daviplata (parser pendiente)</option></select></label><button className="button primary" disabled={busy}>Vincular cuenta</button></form></details>}
    <h3>Enviar comprobante</h3>{receivers.some(r=>r.active)?<form className="stack-form" onSubmit={submit}><label>Cuenta receptora<select name="account" required>{receivers.filter(r=>r.active).map(r=><option key={r.account_id} value={r.account_id}>{r.label} · {r.provider}</option>)}</select></label><label>Importe en pesos<input name="amount" inputMode="numeric" required pattern="[0-9]+"/></label><label>Factura A2/A7/A8<input name="invoice" required placeholder="A7-12540" maxLength={33} pattern="[Aa][278][- ]?[0-9]{1,30}"/></label><label>Foto JPG o PNG (máximo 2 MB)<input name="photo" type="file" accept="image/jpeg,image/png" required/></label><button className="button primary" disabled={busy}>Enviar comprobante</button></form>:<p>El administrador debe vincular una cuenta receptora activa.</p>}
    <h3>{reviewer?'Bandeja de validación':'Mis comprobantes'}</h3><button className="button secondary" onClick={()=>void refresh()}>Actualizar</button>
    {claims.map(c=><article className="panel" key={c.claim_id}><strong>{c.invoice_ref} · {formatCurrency(c.amount_minor,'COP')}</strong><p>{status(c)}</p><small>{new Date(c.created_at).toLocaleString('es-CO')}</small><div><button className="button secondary" disabled={busy} onClick={()=>void showPhoto(c)}>Ver comprobante</button>{reviewer&&c.status==='pending'&&<><button className="button primary" disabled={busy||!c.suggested_candidate||connection!=='Actualizado'} onClick={()=>void decide(c,true)}>Confirmar ingreso revisado</button><button className="button quiet" disabled={busy} onClick={()=>void decide(c,false)}>Rechazar</button></>}</div>{photo?.claim===c.claim_id&&<><img src={photo.src} alt="Comprobante privado" style={{maxWidth:'100%',maxHeight:360}}/><button className="button quiet" onClick={()=>setPhoto(null)}>Cerrar foto</button></>}</article>)}
  </section>;
}
