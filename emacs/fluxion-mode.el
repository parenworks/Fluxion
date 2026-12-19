;;; fluxion-mode.el --- Edit Fluxion components and actions -*- lexical-binding: t; -*-

;; Copyright (c) 2026 Glenn Thompson
;; SPDX-License-Identifier: MIT
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: languages, lisp, tools
;; URL: https://github.com/parenworks/Fluxion

;;; Commentary:
;; Enable in a Common Lisp buffer.  Sextant via Eglot supplies route
;; navigation, hover, completion and Flymake diagnostics.  SLY is optional.

;;; Code:
(require 'subr-x)
(require 'xref)
(require 'json)

(declare-function sly-connected-p "sly")
(declare-function sly-eval-async "sly" (sexp &optional cont package env))
(declare-function eglot-completion-at-point "eglot")
(declare-function eglot-managed-p "eglot")

(defgroup fluxion nil "Fluxion applications." :group 'lisp)
(defcustom fluxion-prefix "fx:"
  "Package prefix for inserted forms.  Use an empty string with :use."
  :type 'string)
(defcustom fluxion-preview-url "http://127.0.0.1:5310/"
  "Address of the running development application."
  :type 'string)

(defconst fluxion--definition
  "(\\(?:\\(?:fx\\|fluxion\\(?:\\.components\\)?\\):\\)?\\(defcomponent\\|defaction\\)\\_>\\s-+\\([^() \t\n]+\\)\\(?:\\s-+:\\([[:alnum:]_-]+\\)\\)?")
(defconst fluxion--keywords
  `((,fluxion--definition (1 font-lock-keyword-face) (2 font-lock-type-face))
    ("\\(:data-on-[[:alnum:]-]+\\)\\s-+\"\\(/action/[^/\"]+/[^/\"]+\\)\""
     (1 font-lock-builtin-face) (2 font-lock-function-name-face prepend))))

(defun fluxion--definitions ()
  "List declarations in this buffer without reading or evaluating Lisp."
  (save-excursion
    (goto-char (point-min))
    (let (entries)
      (while (re-search-forward fluxion--definition nil t)
        (let ((start (match-beginning 0))
              (kind (match-string-no-properties 1))
              (name (match-string-no-properties 2))
              (action (match-string-no-properties 3)))
          (unless (save-excursion (nth 8 (syntax-ppss start)))
            (push (cons (if (and action (string-equal-ignore-case kind "defaction"))
                            (format "%s :%s" name action)
                          name) start)
                  entries))))
      (nreverse entries))))

(defun fluxion-browse ()
  "Jump to a component or action declared in this buffer."
  (interactive)
  (let ((entries (fluxion--definitions)))
    (unless entries (user-error "No Fluxion declarations in this buffer"))
    (let ((choice (completing-read "Component or action: " entries nil t)))
      (xref-push-marker-stack)
      (goto-char (cdr (assoc choice entries))))))

(defun fluxion--name (prompt)
  (let ((name (read-string prompt)))
    (unless (string-match-p "\\`[[:alpha:]][[:alnum:]_-]*\\'" name)
      (user-error "Expected a simple component or action name"))
    name))

(defun fluxion-insert-component (name)
  "Insert a component NAME with a reactive slot and an action."
  (interactive (list (fluxion--name "Component: ")))
  (insert (format "(%1$sdefcomponent %2$s
  :id \"%2$s\"
  :slots ((n :cell t :initform 0 :accessor %2$s-value))
  :render
  (spinneret:with-html-string
    (:div :id \"%2$s\"
      (:output (princ-to-string (%2$s-value self)))
      (:button :data-on-click \"/action/%2$s/add\" \"Add one\"))))

(%1$sdefaction %2$s :add (self)
  (%1$swith-transaction (incf (%2$s-value self)))
  nil)
" fluxion-prefix name)))

(defun fluxion-insert-action (class name)
  "Insert a handler for CLASS and action NAME."
  (interactive (list (fluxion--name "Component class: ") (fluxion--name "Action: ")))
  (insert (format "(%sdefaction %s :%s (self)\n  nil)" fluxion-prefix class name))
  (backward-char 4))

(defun fluxion--route-completion ()
  "Limit Eglot's Lisp symbol bounds to the action segment."
  (when (and (fboundp 'eglot-managed-p) (eglot-managed-p)
             (save-excursion
               (looking-back "\"/action/[[:alnum:]_-]+/[[:alnum:]_-]*"
                             (line-beginning-position)))
             (nth 3 (syntax-ppss)))
    (with-syntax-table (copy-syntax-table)
      (modify-syntax-entry ?/ ".")
      (eglot-completion-at-point))))

(defun fluxion-preview ()
  "Open the configured development URL without starting a server."
  (interactive)
  (browse-url fluxion-preview-url))

(defun fluxion-inspect-application (variable)
  "Show live capacity and stream counters for VARIABLE via a connected SLY."
  (interactive (list (read-string "Application variable: " "*app*")))
  (unless (and (fboundp 'sly-connected-p) (sly-connected-p))
    (user-error "Connect SLY to the development image first"))
  (unless (string-match-p "\\`\\(?:[[:alnum:]._-]+::?\\)?\\*[[:alnum:]_-]+\\*\\'" variable)
    (user-error "Expected a variable such as my-app::*app*"))
  (sly-eval-async
      `(slynk:eval-and-grab-output
        ,(format "(write-string (first (third (fluxion.server:health-response %s))))" variable))
    (lambda (reply)
      (let ((stats (json-parse-string (car reply) :object-type 'alist))
            (buffer (get-buffer-create "*Fluxion Inspector*")))
        (with-current-buffer buffer
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert (format "Fluxion    %s\n\n" variable))
            (dolist (item stats)
              (insert (format "%-24s  %s\n" (car item) (cdr item))))
            (goto-char (point-min))
            (special-mode)))
        (display-buffer buffer)))))

(defvar-keymap fluxion-mode-map
  :doc "Commands for Fluxion applications."
  "C-c f n" #'fluxion-insert-component
  "C-c f a" #'fluxion-insert-action
  "C-c f c" #'fluxion-browse
  "C-c f j" #'xref-find-definitions
  "C-c f p" #'fluxion-preview
  "C-c f i" #'fluxion-inspect-application)

;;;###autoload
(define-minor-mode fluxion-mode
  "Add Fluxion editing commands without replacing Lisp mode or its tooling."
  :lighter " Fluxion"
  (if fluxion-mode
      (progn
        (font-lock-add-keywords nil fluxion--keywords 'append)
        (add-hook 'completion-at-point-functions #'fluxion--route-completion -90 t))
    (font-lock-remove-keywords nil fluxion--keywords)
    (remove-hook 'completion-at-point-functions #'fluxion--route-completion t))
  (font-lock-flush))

(provide 'fluxion-mode)
;;; fluxion-mode.el ends here
