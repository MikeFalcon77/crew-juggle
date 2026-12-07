import { useState, type FormEvent } from 'react';
import {
  ArrowRight,
  FlaskConical,
  Link,
  Mail,
  MailCheck,
  ShieldCheck,
  Sparkles,
} from 'lucide-react';
import { BrandIcon } from './BrandIcons';
import { PROVIDER_NAMES, type ProviderId } from './firebase';
import type { DemoUser, SignIn } from './session';

export type EmailAction = 'signin' | 'create' | 'reset' | 'link';

/**
 * Every sign-in method the app knows. `main` ones are the everyday ways in; the rest sit
 * under "Just for SB". Methods we do not support yet stay wired but hidden (`visible: false`).
 */
const PROVIDERS: { id: ProviderId; main: boolean; visible: boolean }[] = [
  { id: 'google', main: true, visible: true },
  { id: 'github', main: true, visible: true },
  { id: 'microsoft', main: false, visible: false },
  { id: 'apple', main: false, visible: false },
  { id: 'facebook', main: false, visible: false },
  { id: 'twitter', main: false, visible: false },
  { id: 'yahoo', main: false, visible: false },
];
const MAIN = PROVIDERS.filter((p) => p.visible && p.main).map((p) => p.id);
const SB = PROVIDERS.filter((p) => p.visible && !p.main).map((p) => p.id);
/** Email and password, email links and password reset: not supported yet. */
const EMAIL_VISIBLE = false;

/** The demo characters, shown on the real sign-in page too (pictures in public/characters). */
const CREW = ['pip', 'zed', 'nova', 'ike', 'mochi'];

/** Sign in through Firebase, or, on a local demo server, by picking a character. */
export default function LoginView({
  mode,
  demoUsers,
  firebaseReady,
  busy,
  error,
  info,
  pendingEmail,
  onProvider,
  onEmail,
  onDemo,
  onVerified,
  onResend,
  onUseAnother,
}: {
  mode: SignIn;
  demoUsers: DemoUser[];
  firebaseReady: boolean;
  busy: boolean;
  error: string;
  info: string;
  pendingEmail: string | null;
  onProvider: (id: ProviderId) => void;
  onEmail: (action: EmailAction, email: string, password: string) => void;
  onDemo: (key: string) => void;
  onVerified: () => void;
  onResend: () => void;
  onUseAnother: () => void;
}) {
  const crews = [...new Set(demoUsers.map((u) => u.crew))];
  const disabled = !firebaseReady || busy;
  return (
    <div className="login-page">
      <div className="login-decoration decoration-one" />
      <div className="login-decoration decoration-two" />
      <div className="login-card">
        <div className="brand">
          <span className="brand-symbol">
            <img src="/icon.svg" alt="" width="45" height="45" />
          </span>
          <span>
            crew-juggle<small>ROUTINES + SHOPPING</small>
          </span>
        </div>
        <span className="eyebrow">YOUR CREW, IN SYNC</span>
        <h1>
          Chores on repeat.
          <br />
          Receipts that read themselves.
        </h1>
        <p>One shared list for your flat, team or club. Everyone sees what's done.</p>
        {mode === 'demo' ? (
          <div className="demo-picker">
            <span className="demo-badge">
              <Sparkles size={14} /> Demo · pick a character
            </span>
            {crews.map((crew) => (
              <section key={crew} aria-label={crew}>
                <h2>{crew}</h2>
                <div className="demo-characters">
                  {demoUsers
                    .filter((u) => u.crew === crew)
                    .map((user) => (
                      <button
                        key={user.key}
                        className={`demo-character demo-${user.key}`}
                        disabled={busy}
                        onClick={() => onDemo(user.key)}
                      >
                        <img src={`/characters/${user.key}.svg`} alt="" width="56" height="56" />
                        <strong>{user.name}</strong>
                        <small>{user.tagline}</small>
                      </button>
                    ))}
                </div>
              </section>
            ))}
            <p className="demo-note">
              Demo data resets when the server restarts. Mochi the cat lives in Flat 4B, has no
              account, and still has a job.
            </p>
          </div>
        ) : pendingEmail !== null ? (
          <section className="verify-email" aria-label="Confirm your email">
            <MailCheck size={30} />
            <h2>Confirm your email</h2>
            <p>
              We sent a link to <strong>{pendingEmail || 'your address'}</strong>. Open it, then
              come back here.
            </p>
            <button className="google-button" disabled={busy} onClick={onVerified}>
              {busy ? <span className="spinner small" /> : <MailCheck size={18} />}
              I've confirmed my email
              <ArrowRight size={18} />
            </button>
            <div className="verify-actions">
              <button className="text-button" disabled={busy} onClick={onResend}>
                Send the mail again
              </button>
              <button className="text-button" disabled={busy} onClick={onUseAnother}>
                Use another account
              </button>
            </div>
          </section>
        ) : (
          <>
            <div className="login-crew" aria-hidden="true">
              <div className="login-crew-faces">
                {CREW.map((key) => (
                  <img key={key} src={`/characters/${key}.svg`} alt="" width="48" height="48" />
                ))}
              </div>
              <small>Pip, Zed, Nova, Ike and Mochi say hi.</small>
            </div>
            <div className="provider-main">
              {MAIN.map((id) => (
                <button
                  key={id}
                  className="auth-button"
                  disabled={disabled}
                  onClick={() => onProvider(id)}
                >
                  {busy ? <span className="spinner small" /> : <BrandIcon id={id} />}
                  Continue with {PROVIDER_NAMES[id]}
                </button>
              ))}
            </div>
            {(SB.length > 0 || EMAIL_VISIBLE) && (
              <section className="sb-providers" aria-label="Just for SB">
                <h2>
                  <FlaskConical size={13} /> Just for SB
                </h2>
                {SB.length > 0 && (
                  <div className="sb-icons">
                    {SB.map((id) => (
                      <button
                        key={id}
                        className="auth-button icon-only"
                        disabled={disabled}
                        aria-label={`Continue with ${PROVIDER_NAMES[id]}`}
                        title={PROVIDER_NAMES[id]}
                        onClick={() => onProvider(id)}
                      >
                        <BrandIcon id={id} size={20} />
                      </button>
                    ))}
                  </div>
                )}
                {EMAIL_VISIBLE && (
                  <>
                    {SB.length > 0 && <div className="auth-divider">or with email</div>}
                    <EmailForm disabled={disabled} onEmail={onEmail} />
                  </>
                )}
              </section>
            )}
          </>
        )}
        {info && (
          <div className="notice info" role="status">
            {info}
          </div>
        )}
        {error && (
          <div className="notice error" role="alert">
            {error}
          </div>
        )}
        {mode !== 'demo' && !firebaseReady && (
          <div className="notice error">Sign-in is not configured on this server.</div>
        )}
        <div className="login-private">
          <ShieldCheck size={15} />
          Only your crew sees your crew's stuff
        </div>
      </div>
      <footer className="login-footer">Open source · built with Rust and Constructor Gears</footer>
    </div>
  );
}

function EmailForm({
  disabled,
  onEmail,
}: {
  disabled: boolean;
  onEmail: (action: EmailAction, email: string, password: string) => void;
}) {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [creating, setCreating] = useState(false);
  function submit(event: FormEvent) {
    event.preventDefault();
    onEmail(creating ? 'create' : 'signin', email.trim(), password);
  }
  return (
    <form className="sb-email" onSubmit={submit} aria-label="Email sign-in">
      <label className="sb-field">
        <span>Email</span>
        <input
          type="email"
          placeholder="you@example.com"
          autoComplete="email"
          required
          value={email}
          onChange={(e) => setEmail(e.target.value)}
        />
      </label>
      <div className="sb-field">
        <div className="sb-field-head">
          <label htmlFor="sb-password">Password</label>
          {!creating && (
            <button
              type="button"
              className="sb-link"
              disabled={disabled || !email.trim()}
              title={email.trim() ? undefined : 'Enter your email first'}
              onClick={() => onEmail('reset', email.trim(), '')}
            >
              Forgot?
            </button>
          )}
        </div>
        <input
          id="sb-password"
          type="password"
          placeholder={creating ? 'At least 6 characters' : '••••••••'}
          autoComplete={creating ? 'new-password' : 'current-password'}
          value={password}
          onChange={(e) => setPassword(e.target.value)}
        />
      </div>
      <button className="auth-primary" type="submit" disabled={disabled}>
        {creating ? 'Create account' : 'Sign in'}
      </button>
      <div className="sb-email-links">
        <span>
          {creating ? 'Have an account?' : 'No account?'}{' '}
          <button type="button" className="sb-link" onClick={() => setCreating(!creating)}>
            {creating ? 'Sign in' : 'Create one'}
          </button>
        </span>
        <button
          type="button"
          className="sb-link"
          disabled={disabled || !email.trim()}
          title={email.trim() ? undefined : 'Enter your email first'}
          onClick={() => onEmail('link', email.trim(), '')}
        >
          <Link size={12} /> Email me a sign-in link
        </button>
      </div>
    </form>
  );
}
