# send-to-term

vim-slime style sending of text from Emacs buffers to terminal and REPL
buffers, with pluggable backends. Successor to
[slime-eat](https://github.com/jam1015/slime-eat).

Built-in backends: **ghostel**, **eat**, **eshell**, **ess** (ESS consoles, sent the way `C-c C-c` sends), **comint**. A backend
is used only when its package is loaded; none is required. Add your own
with `send-to-term-define-backend`.

## Setup (elpaca + use-package)

```elisp
(use-package send-to-term
  :ensure (:host github :repo "jam1015/send-to-term")
  :after evil
  :demand t
  :custom
  (send-to-term-modes '(python-mode python-ts-mode sh-mode))
  :config
  (send-to-term-refresh-hooks)
  (evil-define-key '(normal visual) send-to-term-mode-map
    "gz" #'send-to-term-op))
```

`gz{motion}` sends text; the first send prompts for a target buffer
(`send-to-term-select-target` changes it).

Options: `send-to-term-backends` (order), `send-to-term-bracketed-paste`
(`auto`/`t`/`nil`), `send-to-term-return-delay`, and
`send-to-term-redirect-functions` for packages that move a session to
another buffer (see eshell-ghostel-takeover).
