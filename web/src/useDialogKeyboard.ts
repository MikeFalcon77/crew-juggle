import { useEffect, useRef, useState } from 'react';
export function useDialogKeyboard(busy: boolean, onClose: () => void) {
  const ref = useRef<HTMLElement>(null);
  const current = useRef({ busy, onClose });
  current.current = { busy, onClose };
  // Read during the first render: by the time effects run, autoFocus has moved focus into the dialog.
  const [opener] = useState(() => document.activeElement as HTMLElement | null);
  useEffect(() => {
    const panel = ref.current;
    if (!panel) return;
    function key(event: KeyboardEvent) {
      // Keys from inside the panel, or from the page when focus fell out of it (a field became
      // disabled while saving, or a click landed on plain text); never keys meant for another dialog.
      const target = event.target as Node | null;
      if (!(target && panel!.contains(target)) && target !== document.body) return;
      if (event.key === 'Escape' && !current.current.busy) {
        event.preventDefault();
        current.current.onClose();
      }
      if (event.key === 'Tab') {
        const fields = Array.from(
          panel!.querySelectorAll<HTMLElement>(
            'button:not(:disabled),input:not(:disabled),textarea:not(:disabled),select:not(:disabled),[tabindex="0"]',
          ),
        ).filter((el) => el.getClientRects().length > 0);
        const first = fields[0],
          last = fields.at(-1);
        if (!fields.length) event.preventDefault();
        else if (!panel!.contains(document.activeElement)) {
          event.preventDefault();
          (event.shiftKey ? last : first)?.focus();
        } else if (event.shiftKey && document.activeElement === first) {
          event.preventDefault();
          last?.focus();
        } else if (!event.shiftKey && document.activeElement === last) {
          event.preventDefault();
          first?.focus();
        }
      }
    }
    document.addEventListener('keydown', key);
    return () => {
      document.removeEventListener('keydown', key);
      if (opener?.isConnected) opener.focus();
    };
  }, [opener]);
  return ref;
}
