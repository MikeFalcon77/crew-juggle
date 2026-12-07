import { initializeApp } from 'firebase/app';
import {
  type AuthProvider,
  createUserWithEmailAndPassword,
  FacebookAuthProvider,
  getAdditionalUserInfo,
  getAuth,
  GithubAuthProvider,
  GoogleAuthProvider,
  isSignInWithEmailLink,
  OAuthProvider,
  onIdTokenChanged,
  sendEmailVerification,
  sendPasswordResetEmail,
  sendSignInLinkToEmail,
  signInWithEmailAndPassword,
  signInWithEmailLink,
  signInWithPopup,
  signOut,
  TwitterAuthProvider,
  type User,
  type UserCredential,
} from 'firebase/auth';

const config = {
  apiKey: import.meta.env.VITE_FIREBASE_API_KEY,
  authDomain: import.meta.env.VITE_FIREBASE_AUTH_DOMAIN,
  projectId: import.meta.env.VITE_FIREBASE_PROJECT_ID,
};
export const configured = Boolean(config.apiKey && config.authDomain && config.projectId);
const auth = configured ? getAuth(initializeApp(config)) : null;

/** Sign-in providers that open a popup. */
export type ProviderId =
  'google' | 'github' | 'microsoft' | 'apple' | 'facebook' | 'twitter' | 'yahoo';

export const PROVIDER_NAMES: Record<ProviderId, string> = {
  google: 'Google',
  github: 'GitHub',
  microsoft: 'Microsoft',
  apple: 'Apple',
  facebook: 'Facebook',
  twitter: 'X',
  yahoo: 'Yahoo',
};

function provider(id: ProviderId): AuthProvider {
  switch (id) {
    case 'google':
      return new GoogleAuthProvider();
    case 'github': {
      const github = new GithubAuthProvider();
      github.addScope('user:email');
      return github;
    }
    case 'facebook': {
      const facebook = new FacebookAuthProvider();
      facebook.addScope('email');
      return facebook;
    }
    case 'twitter':
      return new TwitterAuthProvider();
    case 'microsoft':
    case 'apple':
    case 'yahoo': {
      const oauth = new OAuthProvider(`${id}.com`);
      oauth.addScope('email');
      if (id === 'apple') oauth.addScope('name');
      return oauth;
    }
  }
}

function requireAuth() {
  if (!auth) throw new Error('Sign-in is not configured on this server');
  return auth;
}

/**
 * The server accepts only tokens whose email is verified. A user who signed in
 * with an unverified address is therefore "pending": signed in to Firebase,
 * not yet to crew-juggle.
 */
function ready(user: User | null): boolean {
  return Boolean(user && user.email && user.emailVerified);
}

export function currentUserId() {
  const user = auth?.currentUser ?? null;
  return user && ready(user) ? user.uid : '';
}

export function watchUser(
  callback: (loggedIn: boolean, uid?: string) => void,
  pending: (email: string | null) => void = () => {},
) {
  if (!auth) {
    callback(false);
    return () => {};
  }
  // Token changes, not just auth state: verifying the email keeps the same uid
  // and only shows up as a fresh token.
  return onIdTokenChanged(auth, (user) => {
    if (user && !user.email) {
      // The server needs a verified email, and there is none to verify: this
      // account can never get in, so it is signed out rather than left pending.
      void signOut(auth);
      pending(null);
      callback(false);
      return;
    }
    if (user && !ready(user)) {
      pending(user.email);
      callback(false);
      return;
    }
    pending(null);
    callback(Boolean(user), user?.uid);
  });
}

/** Error code for a provider account that shares no email address. */
const NO_EMAIL = 'crew-juggle/no-email';

/**
 * Mails the verification link once, when the account was just created with an
 * unverified address. Later sign-ins do not mail again: the "Confirm your email"
 * screen has "Send the mail again". A failed mail never fails the sign-in.
 */
async function verifyNewAccount(credential: UserCredential) {
  const { user } = credential;
  if (!user.email || user.emailVerified || !getAdditionalUserInfo(credential)?.isNewUser) return;
  try {
    await sendEmailVerification(user);
  } catch {
    /* Rate limit or network: the person can ask for the mail again. */
  }
}

export async function login(id: ProviderId = 'google') {
  const credential = await signInWithPopup(requireAuth(), provider(id));
  if (!credential.user.email) {
    await signOut(requireAuth());
    throw Object.assign(new Error('The account has no email address'), { code: NO_EMAIL });
  }
  await verifyNewAccount(credential);
}

export async function loginWithEmail(email: string, password: string) {
  await verifyNewAccount(await signInWithEmailAndPassword(requireAuth(), email, password));
}

export async function createAccount(email: string, password: string) {
  await verifyNewAccount(await createUserWithEmailAndPassword(requireAuth(), email, password));
}

export async function resetPassword(email: string) {
  await sendPasswordResetEmail(requireAuth(), email);
}

const LINK_EMAIL = 'crew-juggle-link-email';

/** Mails a one-time sign-in link that comes back to this page. */
export async function sendLoginLink(email: string) {
  await sendSignInLinkToEmail(requireAuth(), email, {
    url: `${window.location.origin}/`,
    handleCodeInApp: true,
  });
  try {
    localStorage.setItem(LINK_EMAIL, email);
  } catch {
    /* Private mode: the address is asked for again on return. */
  }
}

let linkSignIn: Promise<boolean> | null = null;

/**
 * Finishes a sign-in link the user just opened. Returns false when the page was
 * not opened from one. Runs once per page load: the link's code works only once,
 * and React may run the calling effect twice.
 */
export function completeLoginLink(askEmail: () => string | null): Promise<boolean> {
  linkSignIn ??= finishLoginLink(askEmail);
  return linkSignIn;
}

async function finishLoginLink(askEmail: () => string | null): Promise<boolean> {
  if (!auth || !isSignInWithEmailLink(auth, window.location.href)) return false;
  let email: string | null = null;
  try {
    email = localStorage.getItem(LINK_EMAIL);
  } catch {
    /* ignore */
  }
  email ||= askEmail();
  if (!email) return false;
  try {
    await signInWithEmailLink(auth, email, window.location.href);
  } finally {
    try {
      localStorage.removeItem(LINK_EMAIL);
    } catch {
      /* ignore */
    }
    window.history.replaceState({}, '', window.location.pathname);
  }
  return true;
}

export async function resendVerification() {
  const user = auth?.currentUser;
  if (user) await sendEmailVerification(user);
}

/** Re-reads the account after the user clicked the link in the mail. */
export async function recheckVerification() {
  const user = auth?.currentUser;
  if (!user) return false;
  await user.reload();
  const fresh = auth!.currentUser;
  if (!fresh || !ready(fresh)) return false;
  // The old ID token still says email_verified=false; the new one also wakes
  // watchUser through onIdTokenChanged.
  await fresh.getIdToken(true);
  return true;
}

export async function logout() {
  if (auth) await signOut(auth);
}

export async function token(force = false) {
  const user = auth?.currentUser ?? null;
  return user && ready(user) ? user.getIdToken(force) : null;
}

/** A sentence for the person, or '' for errors they caused on purpose. */
export function explain(error: unknown, id?: ProviderId): string {
  const code = (error as { code?: string })?.code ?? '';
  const name = id ? PROVIDER_NAMES[id] : 'This sign-in method';
  switch (code) {
    case NO_EMAIL:
      return `Your ${name} account does not share an email address. Make one visible there, or sign in another way.`;
    case 'auth/popup-closed-by-user':
    case 'auth/cancelled-popup-request':
    case 'auth/user-cancelled':
      return '';
    case 'auth/operation-not-allowed':
    case 'auth/configuration-not-found':
    case 'auth/invalid-oauth-client-id':
      return `${name} is not enabled in this Firebase project yet.`;
    case 'auth/account-exists-with-different-credential':
      return 'This email already signs in another way. Use that method instead.';
    case 'auth/popup-blocked':
      return 'The browser blocked the sign-in window. Allow pop-ups and try again.';
    case 'auth/invalid-credential':
    case 'auth/wrong-password':
    case 'auth/user-not-found':
      return 'Wrong email or password.';
    case 'auth/email-already-in-use':
      return 'An account with this email already exists. Sign in instead.';
    case 'auth/weak-password':
      return 'Choose a password of at least 6 characters.';
    case 'auth/invalid-email':
      return 'That email address does not look right.';
    case 'auth/missing-password':
      return 'Enter a password.';
    case 'auth/too-many-requests':
      return 'Too many attempts. Wait a minute and try again.';
    case 'auth/invalid-action-code':
    case 'auth/expired-action-code':
      return 'This sign-in link has expired or was already used. Ask for a new one.';
    default:
      return (error as Error)?.message || 'Sign-in failed.';
  }
}
