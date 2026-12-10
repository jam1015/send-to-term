;;; send-to-term.el --- Send text to a terminal or REPL buffer, vim-slime style -*- lexical-binding: t -*-
;;
;; Copyright (C) 2026 Jordan Mandel
;; Author: Jordan Mandel
;; Created: 2026-12-10
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (evil "1.15.0"))
;; Keywords: terminals, tools, convenience
;;
;; This file is not part of GNU Emacs.
;;
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;;; Commentary:
;;
;; The vim-slime workflow with pluggable terminal backends (successor
;; to slime-eat).  Pick a target buffer, then send a motion, line or
;; region to it with the Evil operator `send-to-term-op' (bind it to
;; `gz').  Opt in per major mode via `send-to-term-modes'.
;;
;; Built-in backends, tried in the order of `send-to-term-backends':
;;
;;   ghostel  ghostel terminal buffers (bracketed paste when the
;;            program has enabled it)
;;   eat      eat terminals, including eshell under `eat-eshell-mode'
;;   eshell   eshell: to the running process if any, else as a command
;;   ess      ESS consoles (M-x R, ...), through ESS's own sending, so
;;            `ess-eval-visibly', busy tracking etc. apply as with C-c C-c
;;   comint   other comint buffers (shell, inferior-python, ...)
;;
;; A backend is only used when its terminal package is loaded; none is
;; required.  Add your own with `send-to-term-define-backend'.
;;
;; `send-to-term-redirect-functions' lets another package say "text for
;; buffer X really belongs in buffer Y"; e.g. eshell-ghostel-takeover
;; redirects an eshell whose program is shown in a ghostel buffer:
;;
;;   (add-hook 'send-to-term-redirect-functions
;;             #'eshell-ghostel-takeover-buffer)
;;
;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'evil)

(declare-function eshell-send-input "esh-mode" (&optional use-region queue-p no-newline))
(declare-function eat-term-send-string "eat" (terminal string))
(declare-function ghostel-send-string "ghostel" (string &optional raw))
(declare-function ghostel-paste-string "ghostel" (string))
(declare-function ghostel-send-key "ghostel" (key-name &optional mods))
(declare-function comint-send-string "comint" (process string))
(declare-function ess-send-string "ess-inf" (process string &optional visibly message type))
(defvar ess-eval-visibly)
(defvar eat-terminal)

(defgroup send-to-term nil
  "Send text to terminal and REPL buffers, vim-slime style."
  :group 'processes
  :prefix "send-to-term-")

(defcustom send-to-term-bracketed-paste 'auto
  "Whether to wrap sent text in bracketed-paste sequences.
`auto': let the backend decide (ghostel pastes bracketed only when
the program enabled it; eat always brackets).  t: always.  nil:
never; send as typed keystrokes.  Set it buffer-locally for REPLs
that mishandle one or the other."
  :type '(choice (const auto) (const t) (const nil)))

(defcustom send-to-term-modes nil
  "Major modes in which `send-to-term-mode' is enabled automatically.
Call `send-to-term-refresh-hooks' after changing it."
  :type '(repeat symbol))

(defvar send-to-term-redirect-functions nil
  "Functions called with a target buffer; may return another buffer.
The first non-nil live buffer returned receives the text instead.")

;;;; Backends

(defvar send-to-term--registry nil
  "Alist of (NAME . PLIST) for every defined backend.")

(defcustom send-to-term-backends '(ghostel eat eshell ess comint)
  "Backends to use, in order of precedence.
The first whose target predicate accepts a buffer handles it."
  :type '(repeat symbol))

(defun send-to-term-define-backend (name &rest props)
  "Define backend NAME with PROPS.
:target-p  function called in a buffer; non-nil if it can take text.
:send      function called in the target buffer with the text."
  (setf (alist-get name send-to-term--registry) props))

(defun send-to-term--backend (buffer)
  "Return (NAME . PROPS) of the first enabled backend for BUFFER."
  (with-current-buffer buffer
    (cl-loop for name in send-to-term-backends
             for entry = (assq name send-to-term--registry)
             when (and entry (ignore-errors
                               (funcall (plist-get (cdr entry) :target-p))))
             return entry)))

(defun send-to-term--ensure-newline (text)
  "Return TEXT ending in a newline."
  (if (string-suffix-p "\n" text) text (concat text "\n")))

(defcustom send-to-term-return-delay 0.05
  "Seconds between a bracketed paste and the Enter that submits it.
REPLs such as Python's swallow an Enter that arrives together with
the end of a paste, leaving a `...' prompt; a short pause fixes it."
  :type 'number)

(defun send-to-term--ghostel-return-later (buffer)
  "Press Enter in ghostel BUFFER after `send-to-term-return-delay'."
  (run-at-time send-to-term-return-delay nil
               (lambda ()
                 (when (buffer-live-p buffer)
                   (with-current-buffer buffer
                     (ghostel-send-key "return"))))))

;; ghostel
(send-to-term-define-backend
 'ghostel
 :target-p (lambda () (derived-mode-p 'ghostel-mode))
 :send (lambda (text)
         ;; Paste including the final newline (ends a Python block),
         ;; then Enter after a pause.  Unbracketed: type it, each
         ;; newline being Enter.
         (let ((text (send-to-term--ensure-newline text)))
           (pcase send-to-term-bracketed-paste
             ('nil (ghostel-send-string
                    (encode-coding-string (string-replace "\n" "\r" text)
                                          'utf-8)))
             ('auto (ghostel-paste-string text)
                    (send-to-term--ghostel-return-later (current-buffer)))
             (_ (ghostel-send-string
                 (encode-coding-string (concat "\e[200~" text "\e[201~")
                                       'utf-8))
                (send-to-term--ghostel-return-later (current-buffer)))))))

;; eat (plain eat buffers and eshell under `eat-eshell-mode')
(send-to-term-define-backend
 'eat
 :target-p (lambda () (and (fboundp 'eat-term-send-string)
                           (bound-and-true-p eat-terminal)))
 :send (lambda (text)
         (if send-to-term-bracketed-paste
             (progn
               (eat-term-send-string eat-terminal "\e[200~")
               (eat-term-send-string eat-terminal text)
               (eat-term-send-string eat-terminal "\e[201~")
               (eat-term-send-string eat-terminal "\r"))
           (eat-term-send-string eat-terminal text)
           (unless (string-suffix-p "\n" text)
             (eat-term-send-string eat-terminal "\r")))))

;; eshell
(send-to-term-define-backend
 'eshell
 :target-p (lambda () (derived-mode-p 'eshell-mode))
 :send (lambda (text)
         ;; A running program gets the text as input; otherwise eshell
         ;; runs it as a command.
         (if-let* ((proc (get-buffer-process (current-buffer))))
             (process-send-string proc (send-to-term--ensure-newline text))
           (goto-char (point-max))
           (insert (string-trim-right text "\n"))
           (eshell-send-input))))

;; ESS (before comint: its consoles are comint buffers too)
(send-to-term-define-backend
 'ess
 :target-p (lambda () (and (derived-mode-p 'inferior-ess-mode)
                           (fboundp 'ess-send-string)
                           (get-buffer-process (current-buffer))))
 :send (lambda (text)
         ;; ESS adds the newline itself; a trailing one would show as an
         ;; empty continuation line.
         (ess-send-string (get-buffer-process (current-buffer))
                          (string-trim-right text "\n+")
                          ess-eval-visibly)))

;; comint
(send-to-term-define-backend
 'comint
 :target-p (lambda () (and (derived-mode-p 'comint-mode)
                           (get-buffer-process (current-buffer))))
 :send (lambda (text)
         (comint-send-string (get-buffer-process (current-buffer))
                             (send-to-term--ensure-newline text))))

;;;; Targets

(defvar-local send-to-term-target-buffer nil
  "Buffer the current buffer sends to.")

(defvar send-to-term--last-target nil
  "The most recently selected target, offered as the default.")

(defun send-to-term--target-p (buffer)
  "Non-nil if some backend can send to BUFFER."
  (and (buffer-live-p buffer) (send-to-term--backend buffer) t))

(defun send-to-term--targets ()
  "Live buffers usable as targets."
  (seq-filter #'send-to-term--target-p (buffer-list)))

(defun send-to-term--annotate (name)
  "Annotation for candidate NAME in `send-to-term-select-target'."
  (when-let* ((buf (get-buffer name)))
    (let* ((backend (car (send-to-term--backend buf)))
           (proc (get-buffer-process buf))
           (cmd (and proc (car (process-command proc))))
           (dir (buffer-local-value 'default-directory buf)))
      (format "  [%s%s]  %s"
              backend
              (if cmd (concat " " (file-name-nondirectory cmd)) "")
              (abbreviate-file-name (or dir ""))))))

;;;###autoload
(defun send-to-term-select-target (buffer)
  "Make BUFFER the target of the current buffer."
  (interactive
   (let ((cands (mapcar #'buffer-name (send-to-term--targets))))
     (unless cands
       (user-error "No terminal, eshell or REPL buffers to send to"))
     (list (get-buffer
            (let ((completion-extra-properties
                   '(:annotation-function send-to-term--annotate)))
              (completing-read "Send to: " cands nil t nil nil
                               (and (buffer-live-p send-to-term--last-target)
                                    (buffer-name send-to-term--last-target))))))))
  (setq send-to-term-target-buffer buffer
        send-to-term--last-target buffer)
  (message "send-to-term target: %s" (buffer-name buffer)))

(defun send-to-term--ensure-target ()
  "Return the target buffer, prompting when it is unset or gone."
  (unless (send-to-term--target-p send-to-term-target-buffer)
    (call-interactively #'send-to-term-select-target))
  send-to-term-target-buffer)

(defun send-to-term--resolve (buffer)
  "Follow `send-to-term-redirect-functions' from BUFFER."
  (let ((other (run-hook-with-args-until-success
                'send-to-term-redirect-functions buffer)))
    (if (and (buffer-live-p other) (not (eq other buffer)))
        other
      buffer)))

;;;; Sending

;;;###autoload
(defun send-to-term-send-string (text)
  "Send TEXT to the current buffer's target."
  (let* ((buf (send-to-term--resolve (send-to-term--ensure-target)))
         (backend (send-to-term--backend buf)))
    (unless backend
      (user-error "No backend can send to %s" (buffer-name buf)))
    (with-current-buffer buf
      (funcall (plist-get (cdr backend) :send) text))))

(evil-define-operator send-to-term-op (beg end type)
  "Evil operator: send the motion or text object to the target."
  :move-point nil
  (interactive "<R>")
  (let ((text (if (eq type 'line)
                  (buffer-substring-no-properties
                   (save-excursion (goto-char beg) (line-beginning-position))
                   (save-excursion (goto-char end) (line-end-position)))
                (buffer-substring-no-properties beg end))))
    (send-to-term-send-string (concat text "\n"))))

;;;###autoload
(defun send-to-term-send-line ()
  "Send the current line to the target."
  (interactive)
  (send-to-term-op (line-beginning-position) (line-end-position) 'line))

;;;###autoload
(defun send-to-term-send-region (beg end)
  "Send the region from BEG to END to the target."
  (interactive "r")
  (send-to-term-send-string
   (send-to-term--ensure-newline (buffer-substring-no-properties beg end))))

;;;; Mode

(defvar send-to-term-mode-map (make-sparse-keymap)
  "Keymap for `send-to-term-mode'.
Empty by default; bind keys in your config, e.g.:

  (evil-define-key \\='(normal visual) send-to-term-mode-map
    \"gz\" #\\='send-to-term-op)")

;;;###autoload
(define-minor-mode send-to-term-mode
  "Buffer-local mode exposing a keymap for send-to-term commands."
  :lighter " ⇢term"
  :keymap send-to-term-mode-map)

(defvar send-to-term--hooked-modes nil
  "Modes currently hooked by `send-to-term-refresh-hooks'.")

;;;###autoload
(defun send-to-term-refresh-hooks ()
  "Enable `send-to-term-mode' in every mode of `send-to-term-modes'."
  (interactive)
  (dolist (mode send-to-term--hooked-modes)
    (remove-hook (intern (format "%s-hook" mode)) #'send-to-term-mode))
  (setq send-to-term--hooked-modes nil)
  (dolist (mode send-to-term-modes)
    (add-hook (intern (format "%s-hook" mode)) #'send-to-term-mode)
    (push mode send-to-term--hooked-modes)))

(provide 'send-to-term)
;;; send-to-term.el ends here
