import { useState, type FormEvent } from 'react';

type Props = {
  mode: 'request' | 'update';
  onRequest: (email: string) => void;
  onUpdate: (password: string) => void;
  onBack: () => void;
  loading?: boolean;
  error?: string;
  notice?: string;
};

export function PasswordRecovery({ mode, onRequest, onUpdate, onBack, loading = false, error, notice }: Props) {
  const [localError, setLocalError] = useState('');

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    if (mode === 'request') {
      onRequest(String(form.get('email') ?? '').trim());
      return;
    }
    const password = String(form.get('password') ?? '');
    if (password !== String(form.get('confirmPassword') ?? '')) {
      setLocalError('Las contraseñas no coinciden.');
      return;
    }
    setLocalError('');
    onUpdate(password);
  }

  return <main className="center"><section className="config-card recovery-card">
    <div className="brand large"><span className="brand-mark">E</span><span>ENVAX <b>Pay</b></span></div>
    <h1>{mode === 'request' ? 'Recuperá tu acceso' : 'Elegí una contraseña nueva'}</h1>
    <p className="muted">{mode === 'request' ? 'Te enviaremos un enlace si el correo corresponde a una cuenta.' : 'Usá al menos 8 caracteres y no reutilices una contraseña bancaria.'}</p>
    {(error || localError) && <div role="alert" className="alert error">{localError || error}</div>}
    {notice && <div role="status" className="alert success">{notice}</div>}
    <form className="stack-form" onSubmit={submit}>
      {mode === 'request' ? <label>Correo electrónico<input name="email" type="email" autoComplete="email" required maxLength={254} /></label> : <>
        <label>Nueva contraseña<input name="password" type="password" autoComplete="new-password" required minLength={8} maxLength={128} /></label>
        <label>Repetí la contraseña<input name="confirmPassword" type="password" autoComplete="new-password" required minLength={8} maxLength={128} /></label>
      </>}
      <button className="button primary full" disabled={loading}>{mode === 'request' ? 'Enviar enlace' : 'Guardar contraseña'}</button>
    </form>
    <button className="text-button recovery-back" type="button" onClick={onBack}>Volver al ingreso</button>
  </section></main>;
}
