import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import LoginView from './LoginView';

afterEach(cleanup);

function mount(overrides: Partial<Parameters<typeof LoginView>[0]> = {}) {
  const props = {
    mode: 'google' as const,
    demoUsers: [],
    firebaseReady: true,
    busy: false,
    error: '',
    info: '',
    pendingEmail: null,
    onProvider: vi.fn(),
    onEmail: vi.fn(),
    onDemo: vi.fn(),
    onVerified: vi.fn(),
    onResend: vi.fn(),
    onUseAnother: vi.fn(),
    ...overrides,
  };
  render(<LoginView {...props} />);
  return props;
}

describe('LoginView', () => {
  it('offers Google and GitHub', () => {
    const props = mount();
    fireEvent.click(screen.getByRole('button', { name: /Continue with Google/ }));
    expect(props.onProvider).toHaveBeenCalledWith('google');
    fireEvent.click(screen.getByRole('button', { name: /Continue with GitHub/ }));
    expect(props.onProvider).toHaveBeenCalledWith('github');
  });

  it('hides the sign-in methods that are not supported yet', () => {
    mount();
    for (const name of ['Microsoft', 'Apple', 'Facebook', 'X', 'Yahoo']) {
      expect(screen.queryByRole('button', { name: new RegExp(`${name}$`) })).toBeNull();
    }
    expect(screen.queryByLabelText('Email')).toBeNull();
    expect(screen.queryByRole('button', { name: /sign-in link/ })).toBeNull();
    expect(screen.queryByRole('region', { name: 'Just for SB' })).toBeNull();
    expect(screen.getAllByRole('button')).toHaveLength(2);
  });

  it('shows the crew characters above the sign-in buttons', () => {
    mount();
    const faces = [...document.querySelectorAll('.login-crew img')].map((i) =>
      i.getAttribute('src'),
    );
    expect(faces).toEqual(
      ['pip', 'zed', 'nova', 'ike', 'mochi'].map((k) => `/characters/${k}.svg`),
    );
  });

  it('asks to confirm the email while the address is unverified', () => {
    const props = mount({ pendingEmail: 'a@b.co' });
    expect(screen.queryByRole('region', { name: 'Just for SB' })).toBeNull();
    expect(screen.getByText('a@b.co')).toBeTruthy();
    fireEvent.click(screen.getByRole('button', { name: /I've confirmed/ }));
    expect(props.onVerified).toHaveBeenCalled();
  });

  it('shows only the character picker in demo mode', () => {
    mount({
      mode: 'demo',
      demoUsers: [{ key: 'pip', name: 'Pip', crew: 'Flat 4B', tagline: 'Plans everything.' }],
    });
    expect(screen.queryByRole('region', { name: 'Just for SB' })).toBeNull();
    expect(screen.queryByRole('button', { name: /Continue with Google/ })).toBeNull();
    expect(screen.getByRole('button', { name: /Pip/ })).toBeTruthy();
  });
});
