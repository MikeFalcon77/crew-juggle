import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const auth = vi.hoisted(() => ({
  signInWithPopup: vi.fn(),
  signInWithEmailLink: vi.fn(async () => ({})),
  isSignInWithEmailLink: vi.fn(() => true),
  sendEmailVerification: vi.fn(async () => undefined),
  getAdditionalUserInfo: vi.fn(),
  signOut: vi.fn(async () => undefined),
}));

vi.mock('firebase/app', () => ({ initializeApp: vi.fn(() => ({})) }));
vi.mock('firebase/auth', () => {
  class Provider {
    addScope() {}
  }
  return {
    ...auth,
    getAuth: vi.fn(() => ({ currentUser: null })),
    createUserWithEmailAndPassword: vi.fn(),
    signInWithEmailAndPassword: vi.fn(),
    onIdTokenChanged: vi.fn(),
    sendPasswordResetEmail: vi.fn(),
    sendSignInLinkToEmail: vi.fn(),
    GoogleAuthProvider: Provider,
    GithubAuthProvider: Provider,
    FacebookAuthProvider: Provider,
    TwitterAuthProvider: Provider,
    OAuthProvider: Provider,
  };
});

async function load() {
  vi.stubEnv('VITE_FIREBASE_API_KEY', 'key');
  vi.stubEnv('VITE_FIREBASE_AUTH_DOMAIN', 'example.test');
  vi.stubEnv('VITE_FIREBASE_PROJECT_ID', 'project');
  return import('./firebase');
}

function popup(user: { email: string | null; emailVerified: boolean }, isNewUser: boolean) {
  auth.signInWithPopup.mockResolvedValueOnce({ user });
  auth.getAdditionalUserInfo.mockReturnValueOnce({ isNewUser });
}

beforeEach(() => {
  vi.resetModules();
  vi.clearAllMocks();
  // clearAllMocks keeps queued *Once values; a test that stops early must not leak them.
  auth.signInWithPopup.mockReset();
  auth.getAdditionalUserInfo.mockReset();
  auth.sendEmailVerification.mockReset().mockResolvedValue(undefined);
});
afterEach(() => vi.unstubAllEnvs());

describe('login', () => {
  it('signs out an account without an email and says why', async () => {
    const firebase = await load();
    popup({ email: null, emailVerified: false }, true);
    const error = await firebase.login('github').catch((e: unknown) => e);
    expect(auth.signOut).toHaveBeenCalled();
    expect(firebase.explain(error, 'github')).toMatch(/GitHub account does not share an email/);
  });

  it('mails the verification link only for a new account', async () => {
    const firebase = await load();
    popup({ email: 'a@b.co', emailVerified: false }, false);
    await firebase.login('github');
    expect(auth.sendEmailVerification).not.toHaveBeenCalled();

    popup({ email: 'a@b.co', emailVerified: false }, true);
    await firebase.login('github');
    expect(auth.sendEmailVerification).toHaveBeenCalledTimes(1);
  });

  it('does not fail a sign-in when the verification mail fails', async () => {
    const firebase = await load();
    popup({ email: 'a@b.co', emailVerified: false }, true);
    auth.sendEmailVerification.mockRejectedValueOnce({ code: 'auth/too-many-requests' });
    await expect(firebase.login('github')).resolves.toBeUndefined();
  });
});

describe('completeLoginLink', () => {
  it('redeems the link once even when called twice', async () => {
    const firebase = await load();
    localStorage.setItem('crew-juggle-link-email', 'a@b.co');
    const ask = vi.fn(() => null);
    const [first, second] = await Promise.all([
      firebase.completeLoginLink(ask),
      firebase.completeLoginLink(ask),
    ]);
    expect(first).toBe(true);
    expect(second).toBe(true);
    expect(auth.signInWithEmailLink).toHaveBeenCalledTimes(1);
    expect(ask).not.toHaveBeenCalled();
  });
});
