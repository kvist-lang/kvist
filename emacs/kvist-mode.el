;;; kvist-mode.el --- Major mode for Kvist -*- lexical-binding: t; -*-

;; Kvist is a Clojure-shaped syntax that lowers to Odin.  Editing should behave
;; like Clojure editing first, with small Kvist-specific font-lock and
;; indentation adjustments.

(require 'clojure-mode)
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'seq)
(require 'xref)
(require 'compile)

(declare-function kvist--repl-tooling-sync "kvist-eval"
                  (op name source source-file &optional timeout))

;; Optional popup frontend, loaded only when installed.
(declare-function company-mode "company" (&optional arg))
(declare-function company-begin-backend "company" (backend &optional callback))

(defgroup kvist nil
  "Editing support for Kvist."
  :group 'languages)

(defcustom kvist-indent-offset 2
  "Indentation offset for Kvist source."
  :type 'integer
  :group 'kvist)

(defcustom kvist-command "kvist"
  "Kvist executable used by editor commands.
Use a command name on `exec-path' or an explicit executable path."
  :type 'string
  :group 'kvist)

(defcustom kvist-doc-buffer-name "*Kvist Doc*"
  "Buffer name used for Kvist documentation lookup."
  :type 'string
  :group 'kvist)

(defcustom kvist-doc-keybinding (kbd "C-c d")
  "Preferred key binding for Kvist docs at point."
  :type 'sexp
  :group 'kvist)

(defcustom kvist-reload-buffer-name "*Kvist Reload*"
  "Buffer name used for long-running `kvist dev --reload' sessions."
  :type 'string
  :group 'kvist)

(defconst kvist--reload-event-prefix "KVIST_RELOAD_EVENT\t"
  "Prefix used by `kvist dev --reload --json` for structured session events.")

(defconst kvist-special-forms
  '("package" "import" "def" "def-" "defconst" "defconst-" "defvar" "defvar-"
    "defstruct" "defstruct-" "defenum" "defenum-" "defunion" "defunion-"
    "defn" "defn-" "defmacro" "defmacro-" "fn" "odin"
    "let" "block" "do" "if" "when" "cond" "switch" "set!" "mut!" "return" "defer"
    "loop" "recur" "for" "while" "dotimes" "comment" "make" "get" "slice" "nil?" "in" "not-in"
    "type" "typeid" "or-else" "update!" "inc!" "dec!" "toggle!" "negate!"
    "break" "continue" "with-allocator" "with-temp-allocator"
    "when-let" "if-let" "when-ok" "if-ok"
    "tap>"
    "->" "->>")
  "Kvist special forms and syntactic heads.")

(defconst kvist-core-helpers
  '("count" "get" "slice" "empty?" "contains?" "in" "not-in"
    "nil?" "or-else" "update!" "delete!" "doc" "println")
  "Bare core helper forms available for basic completion.")

(defconst kvist-completion-builtins
  (append kvist-special-forms kvist-core-helpers)
  "Static Kvist completions.")

(defconst kvist--kvist-canonical-imports
  '(("arr" . "kvist:arr")
    ("str" . "kvist:str")
    ("map" . "kvist:map")
    ("set" . "kvist:set")
    ("soa" . "kvist:soa"))
  "Canonical explicit imports for compiler-provided Kvist packages.")

(defvar-local kvist--editor-symbol-cache nil
  "Cached full file-context symbol metadata for the current buffer.")

(defvar-local kvist--editor-symbol-stale-cache nil
  "Most recent full file-context symbols for non-blocking UI paths.")

(defvar-local kvist--manual-completion-request nil
  "Non-nil while Kvist completion is explicitly requested by the user.")

(defvar-local kvist--qualified-completion-cache nil
  "Package completion symbols fetched by the most recent explicit TAB.")

(defvar-local kvist--company-completion-candidates nil
  "Candidates exposed by the current explicit Kvist Company completion.")

(defvar-local kvist--company-completion-metadata nil
  "Signature metadata for `kvist--company-completion-candidates'.")

(defvar-local kvist--reload-path-cache nil
  "Cached reload path metadata for the current buffer.")

(defvar-local kvist--reload-last-result nil
  "Most recent reload rebuild result for the current buffer.")

(defvar-local kvist--reload-last-event nil
  "Most recent structured reload session event for the current buffer.")

(defconst kvist-font-lock-keywords
  `((,(regexp-opt kvist-special-forms 'symbols) . font-lock-keyword-face)
    ("\\_<#[[:alnum:]_][[:alnum:]_-]*\\_>" . font-lock-preprocessor-face)
    ("\\_<\\.[[:alnum:]_][[:alnum:]_?!-]*\\_>" . font-lock-constant-face)
    (":[[:alnum:]_][[:alnum:]_?!-]*" . font-lock-builtin-face))
  "Extra font-lock rules for `kvist-mode'.")

(defun kvist--make-syntax-table ()
  "Return a fresh syntax table for `kvist-mode'."
  (let ((table (copy-syntax-table clojure-mode-syntax-table)))
    ;; Keep Clojure/Lisp line comments.
    (modify-syntax-entry ?\; "< b" table)
    (modify-syntax-entry ?\n "> b" table)
    table))

(defvar kvist-mode-syntax-table (kvist--make-syntax-table)
  "Syntax table for `kvist-mode'.")

(setq kvist-mode-syntax-table (kvist--make-syntax-table))

(defun kvist--put-indent (symbol spec)
  "Install Kvist indentation SPEC for SYMBOL."
  (put symbol 'clojure-indent-function spec))

(defun kvist--setup-indentation ()
  "Install Kvist indentation rules on top of `clojure-mode'."
  (dolist (entry '((package . 1)
                   (import . 1)
                   (const . 2)
                   (struct . 1)
                   (enum . 1)
                   (union . 1)
                   (fn . 2)
                   (odin . 1)
                   (let . 1)
                   (loop . 1)
                   (do . 0)
                   (if . 1)
                   (when . 1)
                   (cond . 0)
                   (switch . 1)
                   (set! . 1)
                   (return . 0)
                   (defer . 0)
                   (while . 1)
                   (dotimes . 1)
                   (for . 2)
                   (comment . 0)
                   (with-allocator . 1)
                   (with-temp-allocator . 1)
                   (make . 1)))
    (kvist--put-indent (car entry) (cdr entry))))

(defun kvist--project-root (&optional start)
  "Return an absolute Kvist project root for START or the current buffer."
  (let* ((path (cond
                ((bufferp start) (or (buffer-file-name start) default-directory))
                ((stringp start) start)
                ((buffer-file-name) (buffer-file-name))
                (t default-directory)))
         (dir (if (and path (file-directory-p path))
                  path
                (file-name-directory (expand-file-name path)))))
    ;; `locate-dominating-file' abbreviates home directories to ~/..., but
    ;; subprocess arguments such as references' --root need absolute paths.
    (expand-file-name
     (or (locate-dominating-file dir "src/cli/kvist/main.odin")
         (locate-dominating-file dir "docs/language.md")
         (locate-dominating-file dir ".git")
         dir))))

(defun kvist--file-label (source-file)
  "Return a readable project-relative label for SOURCE-FILE."
  (let* ((root (file-name-as-directory (kvist--project-root source-file)))
         (file (expand-file-name source-file)))
    (if (string-prefix-p root file)
        (file-relative-name file root)
      (file-name-nondirectory file))))

(defun kvist--executable (&optional start)
  "Return the Kvist executable to use for START."
  (ignore start)
  (or (executable-find kvist-command)
      (and (file-name-absolute-p kvist-command)
           (file-executable-p kvist-command)
           kvist-command)
      (error "Could not find kvist executable `%s' on `exec-path'" kvist-command)))

(defun kvist--buffer-missing-closers ()
  "Return closing delimiters needed to make the current buffer parseable."
  (save-excursion
    (let ((opens (nth 9 (syntax-ppss (point-max))))
          (closers ""))
      (dolist (pos opens closers)
        (setq closers
              (concat
               (pcase (char-after pos)
                 (?\( ")")
                 (?\[ "]")
                 (?\{ "}")
                 (_ ""))
               closers))))))

(defun kvist--source-temp-file ()
  "Write the current Kvist buffer to a temporary tooling source file."
  (unless buffer-file-name
    (user-error "Kvist tooling requires a file-backed buffer"))
  (save-excursion
    (let* ((dir (file-name-directory (expand-file-name buffer-file-name)))
           (temp (make-temp-file (expand-file-name ".kvist-symbols-" dir) nil ".tmp")))
      (write-region (point-min) (point-max) temp nil 'silent)
      (let ((closers (kvist--buffer-missing-closers)))
        (when (not (string-empty-p closers))
          (write-region closers nil temp 'append 'silent)))
      temp)))

(defun kvist--call-string (program args)
  "Call PROGRAM with ARGS and return (EXIT-CODE . OUTPUT)."
  (with-temp-buffer
    (let ((exit-code (apply #'call-process program nil t nil args)))
      (cons exit-code (buffer-substring-no-properties (point-min) (point-max))))))

(defun kvist--call-string-in-root (source-file program args)
  "Call PROGRAM with ARGS from SOURCE-FILE's Kvist project root."
  (let ((default-directory (file-name-as-directory (kvist--project-root source-file))))
    (kvist--call-string program args)))

(defun kvist--remap-tooling-input-file (file input source-file)
  "Map temporary tooling FILE locations back to SOURCE-FILE.
INPUT is the source path passed to the CLI.  Imported definitions keep their
reported files; only a definition attributed to the temporary buffer copy is
remapped."
  (if (and file input source-file
           (equal (expand-file-name file) (expand-file-name input)))
      source-file
    file))

(defun kvist--reload-buffer-name (source-file)
  "Return a readable reload buffer name for SOURCE-FILE."
  (format "%s<%s>" kvist-reload-buffer-name (kvist--file-label source-file)))

(defun kvist--reload-source-file ()
  "Return the current file-backed Kvist source path."
  (unless buffer-file-name
    (user-error "Reload workflow requires a file-backed buffer"))
  (expand-file-name buffer-file-name))

(defun kvist--extract-json-object (text)
  "Return the last JSON object found in TEXT, or nil."
  (let ((start (cl-position ?{ text))
        (end (cl-position ?} text :from-end t)))
    (when (and start end (<= start end))
      (substring text start (1+ end)))))

(defun kvist--parse-json-output (text)
  "Parse the last JSON object found in TEXT into an alist."
  (when-let ((json-text (kvist--extract-json-object text)))
    (json-parse-string json-text :object-type 'alist :array-type 'list :null-object nil :false-object nil)))

(defun kvist--reload-paths (&optional refresh)
  "Return reload path metadata for the current buffer.
When REFRESH is non-nil, ignore any cached value."
  (let* ((source-file (kvist--reload-source-file))
         (program (kvist--executable source-file)))
    (if (and (not refresh)
             kvist--reload-path-cache
             (equal (alist-get 'input kvist--reload-path-cache) source-file))
        kvist--reload-path-cache
      (pcase-let ((`(,exit-code . ,output)
                    (kvist--call-string-in-root source-file
                                                program
                                                (list "dev" "--reload" source-file "--print-paths" "--json"))))
        (unless (zerop exit-code)
          (user-error "%s" (string-trim output)))
        (let ((parsed (or (kvist--parse-json-output output)
                          (user-error "Could not parse reload path JSON"))))
          (setq kvist--reload-path-cache parsed)
          parsed)))))

(defun kvist--reload-rebuild-result ()
  "Run a reload rebuild for the current buffer and return parsed JSON."
  (let* ((source-file (kvist--reload-source-file))
         (program (kvist--executable source-file)))
    (save-buffer)
    (pcase-let ((`(,exit-code . ,output)
                  (kvist--call-string-in-root source-file
                                              program
                                              (list "dev" "--reload" source-file "--rebuild" "--json"))))
      (let ((parsed (or (kvist--parse-json-output output)
                        (user-error "%s" (string-trim output)))))
        (setq kvist--reload-last-result parsed)
        (unless (or (zerop exit-code) (alist-get 'ok parsed))
          (user-error "%s" (string-trim output)))
        parsed))))

(defun kvist--reload-command (source-file &optional watch)
  "Return the long-running reload command for SOURCE-FILE.
When WATCH is non-nil, include `--watch'."
  (mapconcat #'shell-quote-argument
             (append (list (kvist--executable source-file)
                           "dev" "--reload" source-file)
                     (when watch (list "--watch"))
                     (list "--json"))
             " "))

(defun kvist--reload-format-paths (paths)
  "Return a readable summary string for reload PATHS."
  (string-join
   (list (format "input: %s" (alist-get 'input paths))
         (format "root_dir: %s" (alist-get 'root_dir paths))
         (format "module_dir: %s" (alist-get 'module_dir paths))
         (format "host_dir: %s" (alist-get 'host_dir paths))
         (format "module_binary: %s" (alist-get 'module_binary paths))
         (format "rebuild_command: %s" (alist-get 'rebuild_command paths))
         (format "watch_command: %s" (alist-get 'watch_command paths))
         (format "run_command: %s" (alist-get 'run_command paths)))
   "\n"))

(defun kvist--reload-parse-event-line (line)
  "Parse one structured reload event LINE."
  (when (string-prefix-p kvist--reload-event-prefix line)
    (kvist--parse-json-output (substring line (length kvist--reload-event-prefix)))))

(defun kvist--reload-handle-event (event)
  "Update buffer-local reload state from EVENT."
  (setq kvist--reload-last-event event)
  (pcase (alist-get 'event event)
    ("started"
     (message "Kvist reload started: generation %s (%s)"
              (alist-get 'generation event)
              (alist-get 'version event)))
    ("reloaded"
     (message "Kvist reload applied: generation %s (%s)"
              (alist-get 'generation event)
              (alist-get 'version event)))
    ("reload_failed"
     (message "Kvist reload failed: %s"
              (or (alist-get 'message event) "<unknown error>")))
    ("checkpoint_error"
     (message "Kvist reload checkpoint error: %s"
              (or (alist-get 'message event) "<unknown error>")))))

(defun kvist--reload-compilation-filter ()
  "Process structured reload events in the current compilation buffer."
  (save-excursion
    (goto-char compilation-filter-start)
    (let ((line-start (line-beginning-position)))
      (goto-char line-start)
      (while (re-search-forward
              (concat "^" (regexp-quote kvist--reload-event-prefix) "\\(.*\\)$")
              (point-max)
              t)
        (when-let ((event (kvist--reload-parse-event-line (match-string-no-properties 0))))
          (kvist--reload-handle-event event))))))

(defun kvist--parse-symbol-line (line file)
  "Parse one `kvist symbols' LINE for FILE."
  (let ((fields (split-string line "\t")))
    (when (>= (length fields) 4)
      (let ((kind (nth 0 fields))
            (name (nth 1 fields))
            (line-text (nth 2 fields))
            (column-text (nth 3 fields))
            (detail (or (nth 4 fields) ""))
            (signature (or (nth 5 fields) ""))
            (doc (or (nth 6 fields) ""))
            (file-text (or (nth 7 fields) "")))
      (list :kind kind
            :name name
            :line (string-to-number line-text)
            :column (string-to-number column-text)
            :detail (or detail "")
            :signature (and signature (not (string-empty-p signature)) signature)
            :doc (kvist--unescape-doc doc)
            :file (if (string-empty-p file-text) file file-text))))))

(defun kvist--parse-symbol-output (output source-file)
  "Parse CLI symbol OUTPUT for SOURCE-FILE."
  (let ((lines (cdr (split-string output "\n" t))))
    (delq nil
          (mapcar (lambda (line)
                    (kvist--parse-symbol-line line source-file))
                  lines))))

(defun kvist--unescape-doc (text)
  "Decode escaped documentation TEXT from `kvist symbols'."
  (let ((i 0)
        (out ""))
    (while (< i (length text))
      (let ((ch (aref text i)))
        (if (and (= ch ?\\) (< (1+ i) (length text)))
            (let ((next (aref text (1+ i))))
              (setq out
                    (concat out
                            (pcase next
                              (?n "\n")
                              (?t "\t")
                              (?r "\r")
                              (?\\ "\\")
                              (_ (char-to-string next)))))
              (setq i (+ i 2)))
          (setq out (concat out (char-to-string ch)))
          (setq i (1+ i)))))
    out))

(defun kvist--symbols (&optional file)
  "Return current buffer symbols from `kvist symbols'."
  (let* ((source-file (or file buffer-file-name))
         (temp (if file nil (kvist--source-temp-file)))
         (input (or temp source-file))
         (program (kvist--executable source-file)))
    (unwind-protect
        (pcase-let ((`(,exit-code . ,output) (kvist--call-string program (list "symbols" input))))
          (unless (zerop exit-code)
            (user-error "%s" (string-trim output)))
          (kvist--parse-symbol-output output source-file))
      (when temp
        (ignore-errors (delete-file temp))))))

(defun kvist--editor-symbols (&optional file)
  "Return full file-context symbols from `kvist editor-symbols'."
  (let* ((source-file (or file buffer-file-name))
         (tick (and (null file) (buffer-chars-modified-tick))))
    (if (and (null file)
             kvist--editor-symbol-cache
             (equal (plist-get kvist--editor-symbol-cache :file) source-file)
             (equal (plist-get kvist--editor-symbol-cache :tick) tick))
        (plist-get kvist--editor-symbol-cache :symbols)
      (let* ((temp (if file nil (kvist--source-temp-file)))
             (input (or temp source-file))
             (program (kvist--executable source-file))
             (symbols
              (unwind-protect
                  (pcase-let ((`(,exit-code . ,output)
                                (kvist--call-string program (list "editor-symbols" input))))
                    (unless (zerop exit-code)
                      (user-error "%s" (string-trim output)))
                    (kvist--parse-symbol-output output source-file))
                (when temp
                  (ignore-errors (delete-file temp))))))
        (when (null file)
          (kvist--store-editor-symbols source-file tick symbols))
        symbols))))

(defun kvist--cached-editor-symbols ()
  "Return cached editor symbols without invoking the Kvist CLI."
  (let ((source-file buffer-file-name)
        (tick (buffer-chars-modified-tick)))
    (cond
     ((and kvist--editor-symbol-cache
           (equal (plist-get kvist--editor-symbol-cache :file) source-file)
           (equal (plist-get kvist--editor-symbol-cache :tick) tick))
      (plist-get kvist--editor-symbol-cache :symbols))
     ((and kvist--editor-symbol-stale-cache
           (equal (plist-get kvist--editor-symbol-stale-cache :file) source-file))
      (plist-get kvist--editor-symbol-stale-cache :symbols)))))

(defun kvist--store-editor-symbols (source-file tick symbols)
  "Store SYMBOLS for SOURCE-FILE and TICK in completion caches."
  (setq kvist--editor-symbol-cache
        (list :file source-file :tick tick :symbols symbols))
  (setq kvist--editor-symbol-stale-cache
        (list :file source-file :symbols symbols)))

(defun kvist--lookup-symbols (identifier &optional file)
  "Return matching file-context symbols for IDENTIFIER via the CLI."
  (catch 'kvist-live-tooling
    (when (and (not file)
             buffer-file-name
             (fboundp 'kvist--repl-tooling-sync))
      (let ((live (kvist--live-tooling-symbols "lookup" identifier)))
        (when live
          (throw 'kvist-live-tooling live))))
    (let* ((source-file (or file buffer-file-name))
         (temp (if file nil (kvist--source-temp-file)))
         (input (or temp source-file))
         (program (kvist--executable source-file)))
    (unwind-protect
        (pcase-let ((`(,exit-code . ,output)
                      (kvist--call-string program (list "lookup" input identifier))))
          (unless (zerop exit-code)
            (user-error "%s" (string-trim output)))
          (let ((lines (cdr (split-string output "\n" t))))
            (delq nil
                  (mapcar (lambda (line)
                            (kvist--parse-symbol-line line source-file))
                          lines))))
      (when temp
        (ignore-errors (delete-file temp)))))))

(defun kvist--doc-text (identifier &optional file)
  "Return rendered documentation text for IDENTIFIER via the CLI."
  (catch 'kvist-live-tooling
    (when (and (not file)
             buffer-file-name
             (fboundp 'kvist--repl-tooling-sync))
      (let ((symbols (kvist--live-tooling-symbols
                      "documentation" identifier)))
        (when symbols
          (throw 'kvist-live-tooling
                 (mapconcat #'kvist--render-symbol-doc symbols "\n")))))
    (let* ((source-file (or file buffer-file-name))
         (temp (if file nil (kvist--source-temp-file)))
         (input (or temp source-file))
         (program (kvist--executable source-file)))
    (unwind-protect
        (pcase-let ((`(,exit-code . ,output)
                      (kvist--call-string program (list "doc" input identifier))))
          (unless (zerop exit-code)
            (user-error "%s" (string-trim output)))
          output)
      (when temp
        (ignore-errors (delete-file temp)))))))

(defun kvist--xref-symbols (identifier &optional file)
  "Return xref symbols for IDENTIFIER via the CLI."
  (catch 'kvist-live-tooling
    (when (and (not file)
             buffer-file-name
             (fboundp 'kvist--repl-tooling-sync))
      (let ((live (kvist--live-tooling-symbols "xref" identifier)))
        (when live
          (throw 'kvist-live-tooling live))))
    (let* ((source-file (or file buffer-file-name))
         (temp (if file nil (kvist--source-temp-file)))
         (input (or temp source-file))
         (program (kvist--executable source-file)))
    (unwind-protect
        (pcase-let ((`(,exit-code . ,output)
                      (kvist--call-string program (list "xref" input identifier))))
          (unless (zerop exit-code)
            (user-error "%s" (string-trim output)))
          (let (symbols)
            (dolist (line (split-string output "\n" t))
              (when (string-match
                     "\\`\\(.*\\):\\([0-9]+\\):\\([0-9]+\\)\t\\([^\t]+\\)\t\\(.+\\)\\'" line)
                (push (list :file (kvist--remap-tooling-input-file
                                   (match-string 1 line) input source-file)
                            :line (string-to-number (match-string 2 line))
                            :column (string-to-number (match-string 3 line))
                            :kind (match-string 4 line)
                            :name (match-string 5 line))
                      symbols)))
            (nreverse symbols)))
      (when temp
        (ignore-errors (delete-file temp)))))))

(defun kvist--complete-symbols (&optional prefix file)
  "Return completion symbols for PREFIX via the CLI."
  (catch 'kvist-live-tooling
    (when (and (not file)
             buffer-file-name
             (fboundp 'kvist--repl-tooling-sync))
      (let ((live (kvist--live-tooling-symbols "complete" (or prefix ""))))
        (when live
          (throw 'kvist-live-tooling live))))
    (let* ((source-file (or file buffer-file-name))
         (temp (if file nil (kvist--source-temp-file)))
         (input (or temp source-file))
         (program (kvist--executable source-file)))
    (unwind-protect
        (pcase-let ((`(,exit-code . ,output)
                      (kvist--call-string
                       program
                       (append (list "complete" input)
                               (when prefix (list prefix))))))
          (unless (zerop exit-code)
            (user-error "%s" (string-trim output)))
          (let ((lines (cdr (split-string output "\n" t))))
            (delq nil
                  (mapcar (lambda (line)
                            (kvist--parse-symbol-line line source-file))
                          lines))))
      (when temp
        (ignore-errors (delete-file temp)))))))

(defun kvist--protocol-symbol (symbol)
  "Convert protocol SYMBOL alist to the plist used by editing features."
  (list :kind (or (alist-get 'kind symbol) "")
        :name (or (alist-get 'name symbol) "")
        :line (or (alist-get 'line symbol) 1)
        :column (or (alist-get 'column symbol) 1)
        :detail (or (alist-get 'detail symbol) "")
        :signature (or (alist-get 'signature symbol) "")
        :doc (kvist--unescape-doc (or (alist-get 'doc symbol) ""))
        :file (or (alist-get 'file symbol) buffer-file-name)))

(defun kvist--live-tooling-symbols (op name)
  "Return structured symbols for live session tooling OP and NAME."
  (let* ((source
          ;; A qualified completion is normally requested while its form is
          ;; structurally incomplete, for example `(arr.'.  The resident
          ;; session already knows the package imports, so avoid making its
          ;; overlay parser reject that deliberately unfinished form.
          (if (and (equal op "complete")
                   (kvist--package-prefix name))
              ""
            (buffer-substring-no-properties (point-min) (point-max))))
         (result (kvist--repl-tooling-sync
                  op name source buffer-file-name))
         (success (plist-get result :success)))
    (when success
      (mapcar #'kvist--protocol-symbol
              (plist-get result :symbols)))))

(defun kvist--render-symbol-doc (symbol)
  "Render one structured SYMBOL as documentation text."
  (string-join
   (delq nil
         (list
          (format "%s %s"
                  (plist-get symbol :kind)
                  (plist-get symbol :name))
          (let ((signature (plist-get symbol :signature)))
            (and signature (not (string-empty-p signature)) signature))
          (let ((detail (plist-get symbol :detail)))
            (and detail (not (string-empty-p detail)) detail))
          (when-let ((file (plist-get symbol :file)))
            (format "%s:%s" file (plist-get symbol :line)))
          ""
          (plist-get symbol :doc)))
   "\n"))

(defun kvist--symbol-bounds ()
  "Return bounds of the Kvist symbol-like token at point."
  (let ((chars "-[:alnum:]_?!+*/<>=.:"))
    (save-excursion
      (skip-chars-backward chars)
      (let ((beg (point)))
        (skip-chars-forward chars)
        (when (< beg (point))
          (cons beg (point)))))))

(defun kvist--normalize-qualified-identifier (identifier)
  "Normalize IDENTIFIER so `pkg/sym' and `pkg.sym' compare consistently."
  (if (string-match "\\`\\([^./]+\\)\\([./]\\)\\(.+\\)\\'" identifier)
      (concat (match-string 1 identifier) "/" (match-string 3 identifier))
    identifier))

(defun kvist--identifier-at-point ()
  "Return a Kvist identifier at point."
  (when-let ((bounds (kvist--symbol-bounds)))
    (kvist--normalize-qualified-identifier
     (string-trim
      (buffer-substring-no-properties (car bounds) (cdr bounds))
      "^:" ":$"))))

(defun kvist--symbol-matches-identifier-p (symbol identifier)
  "Return non-nil if SYMBOL matches IDENTIFIER."
  (let* ((name (kvist--normalize-qualified-identifier (plist-get symbol :name)))
         (identifier (kvist--normalize-qualified-identifier identifier)))
    (or (string= name identifier)
        (string-suffix-p (concat "." identifier) name)
        (string-suffix-p (concat "/" identifier) name))))

(defun kvist--navigable-symbol-p (symbol)
  "Return non-nil when SYMBOL should be treated as a definition target."
  (let ((kind (plist-get symbol :kind))
        (file (plist-get symbol :file)))
    (cond
     ((member kind '("kvist helper" "kvist core"))
      nil)
     ((member kind '("kvist form" "kvist macro" "kvist package"))
      (and file (not (string-empty-p file))))
     (t t))))

(defun kvist--dedupe-symbols-by-name (symbols)
  "Deduplicate SYMBOLS by their :name field, preserving first occurrence."
  (let ((seen (make-hash-table :test #'equal))
        out)
    (dolist (symbol symbols)
      (let ((name (plist-get symbol :name)))
        (unless (gethash name seen)
          (puthash name t seen)
          (push symbol out))))
    (nreverse out)))

(defun kvist--import-present-p (alias path)
  "Return non-nil when current buffer already imports ALIAS from PATH."
  (save-excursion
    (goto-char (point-min))
    (let ((quoted-path (regexp-quote path))
          (quoted-alias (regexp-quote alias)))
      (or (re-search-forward
           (format "^[[:space:]]*(import[[:space:]]+%s[[:space:]]+\"%s\")[[:space:]]*$"
                   quoted-alias quoted-path)
           nil t)
          (re-search-forward
           (format "^[[:space:]]*(import[[:space:]]+\"%s\")[[:space:]]*$"
                   quoted-path)
           nil t)))))

(defun kvist--import-insertion-point ()
  "Return buffer position where a new top-level import should be inserted."
  (save-excursion
    (goto-char (point-min))
    (let ((last-import-end nil)
          (package-end nil))
      (while (re-search-forward "^[[:space:]]*(\\(package\\|import\\)\\_>" nil t)
        (beginning-of-line)
        (let ((head (match-string 1)))
          (condition-case nil
              (let ((end (save-excursion
                           (forward-sexp 1)
                           (point))))
                (if (string= head "package")
                    (setq package-end end)
                  (setq last-import-end end))
                (goto-char end))
            (error
             (goto-char (line-end-position))))))
      (or last-import-end package-end (point-min)))))

(defun kvist--ensure-kvist-package-import (alias)
  "Ensure current buffer imports the canonical Kvist package ALIAS."
  (when-let ((path (cdr (assoc alias kvist--kvist-canonical-imports))))
    (unless (kvist--import-present-p alias path)
      (save-excursion
        (goto-char (kvist--import-insertion-point))
        (unless (bolp)
          (insert "\n"))
        (insert (format "(import %s \"%s\")\n" alias path))
        (unless (looking-at-p "\n")
          (insert "\n"))))))

(defun kvist--maybe-auto-import-qualified-symbol (&optional identifier)
  "Insert a canonical Kvist package import for IDENTIFIER when appropriate."
  (when-let* ((identifier (or identifier (kvist--identifier-at-point)))
              (package-prefix (kvist--package-prefix identifier)))
    (kvist--ensure-kvist-package-import (car package-prefix))))

(defun kvist--xref-backend () 'kvist)

(cl-defmethod xref-backend-identifier-at-point ((_backend (eql kvist)))
  (kvist--identifier-at-point))

(cl-defmethod xref-backend-identifier-completion-table ((_backend (eql kvist)))
  "Complete identifiers from the source buffer that requested xref."
  (let ((source-buffer (current-buffer)))
    (completion-table-dynamic
     (lambda (_prefix)
       (with-current-buffer source-buffer
         (delete-dups
          (mapcar (lambda (symbol) (plist-get symbol :name))
                  (kvist--editor-symbols))))))))

(cl-defmethod xref-backend-definitions ((_backend (eql kvist)) identifier)
  "Prefer a lexical definition at point, then try the session and library."
  (or (and buffer-file-name (equal identifier (kvist--identifier-at-point))
           (ignore-errors (kvist--source-xrefs identifier t)))
      (kvist--symbol-definitions identifier)))

(defun kvist--symbol-definitions (identifier)
  (let* ((xref-matches (seq-filter
                        #'kvist--navigable-symbol-p
                        (or (ignore-errors (kvist--xref-symbols identifier)) nil)))
         (lookup-matches (seq-filter
                          #'kvist--navigable-symbol-p
                          (or (ignore-errors (kvist--lookup-symbols identifier)) nil)))
         (editor-matches (seq-filter
                          #'kvist--navigable-symbol-p
                          (let* ((editor-symbols (ignore-errors (kvist--editor-symbols))))
                            (seq-filter (lambda (symbol)
                                          (kvist--symbol-matches-identifier-p symbol identifier))
                                        editor-symbols))))
         (matches (or xref-matches lookup-matches editor-matches)))
    (mapcar
     (lambda (symbol)
       (let ((file (or (plist-get symbol :file) (buffer-file-name)))
             (line (plist-get symbol :line))
             (column (max 0 (1- (plist-get symbol :column)))))
         (xref-make
          (format "%s %s" (plist-get symbol :kind) (plist-get symbol :name))
          (xref-make-file-location file line column))))
     matches)))

(defun kvist--reference-column (file line byte-column)
  "Convert a one-based UTF-8 BYTE-COLUMN in FILE at LINE to an xref column."
  (let ((existing (find-buffer-visiting file))
        (temporary (generate-new-buffer " *kvist-reference-source*")))
    (unwind-protect
        (with-current-buffer (or existing temporary)
          (unless existing (insert-file-contents file))
          (save-restriction
            (widen)
            (save-excursion
              (goto-char (point-min))
              (forward-line (1- line))
              (let* ((start (point))
                     (target (byte-to-position (+ (position-bytes start)
                                                 (1- byte-column)))))
                (max 0 (- (or target start) start))))))
      (kill-buffer temporary))))

(cl-defmethod xref-backend-references ((_backend (eql kvist)) identifier)
  "Find source references to IDENTIFIER, using the unsaved buffer at point."
  (kvist--source-xrefs identifier nil))

(defun kvist--source-xrefs (identifier definitions)
  "Query source uses of IDENTIFIER or, with DEFINITIONS, its declarations."
  (unless buffer-file-name
    (user-error "Kvist references requires a file-backed buffer"))
  (save-restriction
    (widen)
    (let* ((source-file (expand-file-name buffer-file-name))
           (program (kvist--executable source-file))
           (root (kvist--project-root source-file))
           (bounds (kvist--symbol-bounds))
           (at-point (equal identifier (kvist--identifier-at-point)))
           (position (and at-point bounds (car bounds)))
           (line (and position (line-number-at-pos position)))
           (column (and position
                        (save-excursion
                          (goto-char position)
                          (1+ (- (position-bytes position)
                                 (position-bytes (line-beginning-position)))))))
           (temp (kvist--source-temp-file)))
      (unwind-protect
          (pcase-let* ((args (append (list (if definitions "xref" "references")
                                          source-file identifier "--root" root "--source" temp)
                                    (when position
                                      (list "--line" (number-to-string line)
                                            "--column" (number-to-string column)))))
                      (`(,exit-code . ,output)
                       (kvist--call-string-in-root source-file program args)))
            (unless (zerop exit-code)
              (user-error "%s" (string-trim output)))
            (let (references)
              (dolist (row (split-string output "\n" t))
                (when (string-match
                       "\\`\\(.*\\):\\([0-9]+\\):\\([0-9]+\\)\t\\([^\t]*\\)\t\\(.*\\)\\'" row)
                  (let* ((reported-file (match-string 1 row))
                         (line (string-to-number (match-string 2 row)))
                         (byte-column (string-to-number (match-string 3 row)))
                         (summary (if definitions
                                      (concat (match-string 4 row) " " (match-string 5 row))
                                    (match-string 5 row)))
                         (file (if (file-equal-p reported-file source-file)
                                   source-file reported-file))
                         ;; Compiler columns count UTF-8 bytes; xref uses chars.
                         (column (kvist--reference-column file line byte-column)))
                    (push (xref-make summary (xref-make-file-location file line column))
                          references))))
              (nreverse references)))
        (ignore-errors (delete-file temp))))))

(defun kvist-find-usages ()
  "Show a navigable list of references to the Kvist symbol at point.
With a prefix argument, or without a symbol at point, prompt for a symbol."
  (interactive)
  (let ((xref-prompt-for-identifier nil))
    (call-interactively #'xref-find-references)))

(defun kvist--requirement-form-bounds ()
  "Return the bounds of the outer form at point, or nil between forms."
  (save-excursion
    (let* ((state (syntax-ppss))
           (start (or (car (nth 9 state))
                      (unless (nth 8 state)
                        (cond ((eq (char-after) ?\() (point))
                              ((eq (char-before) ?\))
                               (ignore-errors (scan-sexps (point) -1))))))))
      (when start
        ;; The tooling snapshot can supply closing delimiters at EOF.
        (cons start (or (ignore-errors (scan-sexps start 1)) (point-max)))))))

(defun kvist--requirement-in-form-p (line column bounds)
  "Test whether LINE and UTF-8 byte COLUMN lie within BOUNDS."
  (save-excursion
    (goto-char (point-min))
    (forward-line (1- (string-to-number line)))
    (let ((pos (+ (position-bytes (point)) (1- (string-to-number column)))))
      (and (<= (position-bytes (car bounds)) pos)
           (< pos (position-bytes (cdr bounds)))))))

(defun kvist--parse-requirements (output root bounds)
  "Return xrefs for CLI OUTPUT in ROOT, restricted to declaration BOUNDS."
  (let ((rows (split-string output "\n" t))
        results)
    (unless (equal (pop rows)
                   (concat "file\tline\tcolumn\tdeclaration\tkind\tsubject\tprotocol\t"
                           "target_file\ttarget_line\ttarget_column\tdetail"))
      (user-error "Unexpected output from kvist requirements"))
    (dolist (row rows (nreverse results))
      (pcase (split-string row "\t" nil)
        (`(,_file ,line ,column ,name ,kind ,subject ,protocol
                 ,target ,target-line ,target-column ,detail)
         ;; Scope by declaration location, even when overloads share a name.
         (when (or (null bounds) (kvist--requirement-in-form-p line column bounds))
           (let* ((file (expand-file-name target root))
                  (line (string-to-number target-line))
                  (column (kvist--reference-column file line (string-to-number target-column)))
                  (path (string-remove-prefix (concat name " -> ") detail))
                  (via (if (or (string-empty-p path) (equal path protocol))
                           "" (concat " via " path)))
                  (summary (format "%s  %s requires %s (%s%s)" name subject protocol kind via)))
             (push (xref-make summary (xref-make-file-location file line column))
                   results))))
        (_ (user-error "Malformed row from kvist requirements"))))))

(define-minor-mode kvist-directory-inspection-mode
  "Inspect this buffer in its directory package, even without an entry file.
Affects package context, protocol requirements and local lifetimes.
All other files come from disk.  Compilation and lookup are unchanged."
  :lighter " KvistDir"
  :group 'kvist)

(defun kvist--inspection-xrefs (location whole-file command flags parser label)
  "Run COMMAND with FLAGS on the buffer at LOCATION and parse with PARSER.
Restrict to its outer form unless WHOLE-FILE.  LABEL describes the results."
  (unless (marker-buffer location)
    (user-error "The Kvist source buffer has been closed"))
  (with-current-buffer (marker-buffer location)
    (save-restriction
      (widen)
      (save-excursion
        (goto-char location)
        (let* ((source (expand-file-name buffer-file-name))
               (program (kvist--executable source))
               (bounds (unless whole-file (kvist--requirement-form-bounds)))
               (temp (kvist--source-temp-file)))
          (unwind-protect
              (pcase-let ((`(,status . ,output)
                           (kvist--call-string-in-root
                            source program (append (list command source) flags
                                                   (when kvist-directory-inspection-mode '("--directory"))
                                                   (list "--source" temp)))))
                (unless (zerop status)
                  (user-error "%s" (string-trim output)))
                (or (funcall parser output (kvist--project-root source) bounds)
                    (user-error "No %s in this %s" label
                                (if bounds "declaration" "file"))))
            (delete-file temp)))))))

(defun kvist--parse-package-context (output root _bounds)
  "Return xrefs for every file and explicit import in OUTPUT relative to ROOT."
  (let ((rows (split-string output "\n" t))
        results)
    (unless (equal (pop rows) "file\tline\tcolumn\tpackage\tselection\tkind\tdetail")
      (user-error "Unexpected output from kvist package-context"))
    (dolist (row rows (nreverse results))
      (pcase (split-string row "\t" nil)
        (`(,path ,line ,column ,package ,selection ,kind ,detail)
         (let* ((file (expand-file-name path root))
                (ln (string-to-number line))
                (col (kvist--reference-column file ln (string-to-number column)))
                (summary (format "%s  %s  %s" selection
                                 (if (string-empty-p package) "(no package)" package)
                                 (if (equal kind "file") detail (kvist--unescape-doc detail)))))
           (push (xref-make summary (xref-make-file-location file ln col)) results)))
        (_ (user-error "Malformed row from kvist package-context"))))))

(defun kvist-show-package-context ()
  "Show selected files, excluded siblings and their imports.
Toggle `kvist-directory-inspection-mode' in the source buffer and
refresh with `g' to compare with a directory import."
  (interactive)
  (unless buffer-file-name
    (user-error "Open a Kvist file to inspect its package"))
  (let ((location (point-marker)))
    (xref-show-xrefs
     (lambda ()
       (kvist--inspection-xrefs location t "package-context" nil
                                #'kvist--parse-package-context "package files"))
     nil)))

(defun kvist-show-requirements (&optional whole-file)
  "Show declared and inferred protocol requirements for the form at point.
With a prefix argument WHOLE-FILE, or between forms, show the entire file.
Select a result to visit its evidence.  Refresh with `g' after editing."
  (interactive "P")
  (unless buffer-file-name
    (user-error "Open a Kvist file to inspect protocol requirements"))
  (let ((location (point-marker)))
    (xref-show-xrefs
     (lambda ()
       (kvist--inspection-xrefs location whole-file "requirements" nil
                                #'kvist--parse-requirements "protocol requirements"))
     nil)))

(defun kvist--parse-local-lifetimes (output root bounds)
  "Return local lifetime xrefs from OUTPUT in ROOT, scoped to BOUNDS."
  (let ((rows (split-string output "\n" t))
        (current-line 1)
        results)
    (unless (equal (pop rows) (concat "file\tline\tcolumn\tdeclaration\tlocal\t"
                                     "binding_line\tbinding_column\tkind\tdetail"))
      (user-error "Unexpected output from kvist lifetimes --locals"))
    ;; The compiler emits only the current source, in order.  Walk the buffer
    ;; once, including for a file with thousands of lifetime events.
    (save-excursion
      (goto-char (point-min))
      (dolist (row rows (nreverse results))
        (pcase (split-string row "\t" nil)
          (`(,source ,line ,column ,name ,local ,bl ,bc ,kind ,detail)
           (let ((line (string-to-number line)))
             (forward-line (- line current-line))
             (setq current-line line)
             (let ((pos (byte-to-position (+ (position-bytes (point))
                                             (1- (string-to-number column))))))
               (when (and pos (or (null bounds) (and (<= (car bounds) pos) (< pos (cdr bounds)))))
                 (push (xref-make (format "%s  %s (%s:%s)  %s  %s" name local bl bc kind detail)
                                  (xref-make-file-location (expand-file-name source root)
                                                           line (- pos (point))))
                       results)))))
          (_ (user-error "Malformed row from kvist lifetimes --locals")))))))

(defun kvist-show-local-lifetimes (&optional whole-file)
  "Show local lifetimes, transfer targets and exits for the enclosing form.
Details include branch conditions and possible origins of reassigned owners.
With a prefix argument WHOLE-FILE, or between forms, show the entire file.
Select a result to visit the event.  Refresh with `g' after editing."
  (interactive "P")
  (unless buffer-file-name
    (user-error "Open a Kvist file to inspect local lifetimes"))
  (let ((location (point-marker)))
    (xref-show-xrefs
     (lambda ()
       (kvist--inspection-xrefs location whole-file "lifetimes" '("--locals")
                                #'kvist--parse-local-lifetimes "local lifetime events"))
     nil)))

(defun kvist--completion-bounds ()
  "Return completion bounds for Kvist symbols."
  (kvist--symbol-bounds))

(defun kvist--package-prefix (identifier)
  "Return (ALIAS . SEP) when IDENTIFIER starts a qualified package symbol."
  (when (and identifier
             (string-match "\\`\\([^./]+\\)\\([./]\\)\\([^./]*\\)\\'" identifier))
    (cons (match-string 1 identifier) (match-string 2 identifier))))

(defun kvist--explicit-completion-request-p (&optional _identifier)
  "Return non-nil when the user explicitly requested completion."
  (or kvist--manual-completion-request
      (memq this-command
            '(completion-at-point
              indent-for-tab-command
              kvist-indent-or-complete
              kvist-complete-at-point))))

(defun kvist--qualified-completion-key (identifier)
  "Return stable package-prefix cache key for IDENTIFIER, or nil."
  (when-let ((prefix (kvist--package-prefix identifier)))
    ;; `kvist--identifier-at-point' normalizes a completed dot-qualified name
    ;; to protocol spelling (`arr/r'), while the unfinished `arr.' remains as
    ;; typed.  Both belong to the same package completion session.
    (concat (car prefix) ".")))

(defun kvist--completion-symbols (&optional identifier)
  "Return completion symbols for IDENTIFIER context."
  (let* ((explicit (kvist--explicit-completion-request-p identifier))
         (qualified-key (kvist--qualified-completion-key identifier))
         (cached-qualified
          (and qualified-key
               (equal qualified-key
                      (plist-get kvist--qualified-completion-cache :key))
               (plist-get kvist--qualified-completion-cache :symbols)))
         (fresh
          (when explicit
            (or (when (and (derived-mode-p 'kvist-repl-mode)
                           (fboundp 'kvist--repl-completion-symbols))
                  (ignore-errors
                    (kvist--repl-completion-symbols (or identifier ""))))
                (when buffer-file-name
                  ;; This is the one-shot CLI equivalent of the live
                  ;; session's `complete' operation.
                  (ignore-errors (kvist--complete-symbols identifier)))))))
    (when (and qualified-key fresh)
      (setq kvist--qualified-completion-cache
            (list :key qualified-key :symbols fresh)))
    (or fresh
        cached-qualified
        ;; Do not let passive popup frontends turn `.' or every following
        ;; keystroke into synchronous compiler work.  TAB populates the cache;
        ;; subsequent filtering happens entirely in Emacs.
        (unless qualified-key
          (or (kvist--cached-editor-symbols)
              (when (not identifier)
                (ignore-errors (kvist--symbols))))))))

(defun kvist--completion-display-name (name)
  "Return editor spelling for the protocol symbol NAME.

The protocol may spell a qualified name as `alias/member'.  Do not replace a
bare slash: `/` is itself a valid Kvist completion candidate."
  (if (string-match "\\`\\([^/]+\\)/\\(.+\\)\\'" name)
      (concat (match-string 1 name) "." (match-string 2 name))
    name))

(defun kvist--completion-candidates (&optional symbols supplied)
  "Return completion candidates appropriate for the symbol at point."
  (let* ((identifier (kvist--identifier-at-point))
         (symbols (if supplied
                      symbols
                    (kvist--completion-symbols identifier))))
    (delete-dups
     (mapcar
      (lambda (symbol)
        (kvist--completion-display-name (plist-get symbol :name)))
      symbols))))

(defun kvist--completion-exit (completed status)
  "Handle completion of COMPLETED with STATUS."
  (when (eq status 'finished)
    (kvist--maybe-auto-import-qualified-symbol completed)))

(defun kvist--completion-metadata (identifier &optional symbols supplied)
  "Return symbol metadata alist keyed by display name for IDENTIFIER context."
  (let* ((identifier (or identifier (kvist--identifier-at-point)))
         (symbols (if supplied
                      symbols
                    (kvist--completion-symbols identifier))))
    (let (table)
      (dolist (symbol symbols)
        (let* ((name (plist-get symbol :name))
               (normalized (kvist--normalize-qualified-identifier name))
               (display (kvist--completion-display-name name)))
          (unless (assoc display table)
            (let ((signature (or (plist-get symbol :signature) "")))
              (push (cons display
                          (if (string-empty-p signature)
                              normalized
                            signature))
                    table)))))
      table)))

(defun kvist--completion-annotation (metadata)
  "Return annotation function using completion METADATA."
  (lambda (candidate)
    (when-let ((entry (assoc candidate metadata)))
      (format "  %s" (cdr entry)))))

(defun kvist--completion-table (candidates metadata)
  "Return a completion table for CANDIDATES with completion METADATA."
  (lambda (string pred action)
    (if (eq action 'metadata)
        `(metadata (annotation-function . ,(kvist--completion-annotation metadata)))
      (complete-with-action action candidates string pred))))

(defun kvist--symbol-doc-candidates (identifier)
  "Return documentation candidates for IDENTIFIER."
  (let* ((matches (or (ignore-errors (kvist--lookup-symbols identifier))
                      (let* ((symbols (ignore-errors (kvist--editor-symbols))))
                        (seq-filter (lambda (symbol)
                                      (kvist--symbol-matches-identifier-p symbol identifier))
                                    symbols)))))
    (seq-filter (lambda (symbol)
                  (or (not (string-empty-p (or (plist-get symbol :doc) "")))
                      (not (string-empty-p (or (plist-get symbol :signature) "")))))
                matches)))

(defun kvist--show-doc-text (text)
  "Show documentation buffer TEXT."
  (let ((buffer (get-buffer-create kvist-doc-buffer-name)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert text)
        (unless (bolp)
          (insert "\n"))
        (goto-char (point-min))
        (special-mode)))
    (display-buffer buffer)))

(defun kvist--show-doc (symbol)
  "Show documentation for SYMBOL."
  (let ((buffer (get-buffer-create kvist-doc-buffer-name))
        (name (plist-get symbol :name))
        (kind (plist-get symbol :kind))
        (signature (plist-get symbol :signature))
        (detail (plist-get symbol :detail))
        (doc (plist-get symbol :doc))
        (file (plist-get symbol :file))
        (line (plist-get symbol :line)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "%s %s\n" kind name))
        (when (and signature (not (string-empty-p signature)))
          (insert (format "%s\n" signature)))
        (when (and detail (not (string-empty-p detail)))
          (insert (format "%s\n" detail)))
        (when file
          (insert (format "%s:%s\n" file line)))
        (insert "\n")
        (insert doc)
        (insert "\n")
        (goto-char (point-min))
        (special-mode)))
    (display-buffer buffer)))

(defun kvist--eldoc-string (symbol)
  "Return a one-line Eldoc string for SYMBOL."
  (let* ((name (plist-get symbol :name))
         (signature (or (plist-get symbol :signature) name))
         (doc (string-trim (or (plist-get symbol :doc) "")))
         (doc-line (car (split-string doc "\n" t))))
    (if (and doc-line (not (string-empty-p doc-line)))
        (format "%s -- %s" signature doc-line)
      signature)))

(defun kvist--eldoc-from-completion-prefix (identifier)
  "Return Eldoc text from a unique completion match for IDENTIFIER."
  (let* ((symbols (kvist--cached-editor-symbols))
         (metadata (kvist--completion-metadata identifier))
         (package-prefix (kvist--package-prefix identifier))
         (candidates
          (delete-dups
           (mapcar
            (lambda (symbol)
              (let ((name (plist-get symbol :name)))
                (if (and package-prefix
                         (string= (cdr package-prefix) "."))
                    (replace-regexp-in-string "/" "." name t t)
                  (replace-regexp-in-string "\\." "/" name t t))))
            symbols))))
    (when (= (length candidates) 1)
      (when-let ((entry (assoc (car candidates) metadata)))
        (cdr entry)))))

(defun kvist-eldoc-function (&rest _ignored)
  "Return Eldoc text for the Kvist symbol at point."
  (when-let ((identifier (kvist--identifier-at-point)))
    (if-let ((matches (let ((symbols
                             (or (when (and buffer-file-name
                                            (fboundp
                                             'kvist--repl-tooling-sync))
                                   (ignore-errors
                                     (kvist--live-tooling-symbols
                                      "lookup" identifier)))
                                 (kvist--cached-editor-symbols))))
                        (seq-filter (lambda (symbol)
                                      (kvist--symbol-matches-identifier-p symbol identifier))
                                    symbols))))
        (let* ((normalized (kvist--normalize-qualified-identifier identifier))
               (exact (seq-find (lambda (symbol)
                                  (string=
                                   (kvist--normalize-qualified-identifier
                                    (plist-get symbol :name))
                                   normalized))
                                matches))
               (symbol (or exact (car matches))))
          (kvist--eldoc-string symbol))
      (kvist--eldoc-from-completion-prefix identifier))))

;;;###autoload
(defun kvist-doc-at-point ()
  "Show documentation for the Kvist or imported Odin symbol at point."
  (interactive)
  (let ((identifier (or (kvist--identifier-at-point)
                        (user-error "No symbol at point"))))
    (if-let ((text (ignore-errors (kvist--doc-text identifier))))
        (kvist--show-doc-text text)
      (let ((matches (kvist--symbol-doc-candidates identifier)))
        (cond
         ((null matches)
          (user-error "No docs found for %s" identifier))
         ((= (length matches) 1)
          (kvist--show-doc (car matches)))
         (t
          (let* ((names (mapcar (lambda (symbol)
                                  (format "%s %s" (plist-get symbol :kind) (plist-get symbol :name)))
                                matches))
                 (choice (completing-read "Doc: " names nil t)))
            (kvist--show-doc (nth (cl-position choice names :test #'equal) matches)))))))))

;;;###autoload
(defun kvist-reload-show-paths (&optional refresh)
  "Show reload path metadata for the current Kvist buffer.
With prefix argument REFRESH, re-read the path metadata from the CLI."
  (interactive "P")
  (let ((paths (kvist--reload-paths refresh)))
    (with-current-buffer (get-buffer-create "*Kvist Reload Paths*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (kvist--reload-format-paths paths))
        (insert "\n")
        (goto-char (point-min))
        (special-mode))
      (display-buffer (current-buffer)))))

;;;###autoload
(defun kvist-reload-start ()
  "Start a long-running `kvist dev --reload' session for the current buffer."
  (interactive)
  (save-buffer)
  (let* ((source-file (kvist--reload-source-file))
         (default-directory (file-name-as-directory (kvist--project-root source-file)))
         (command (kvist--reload-command source-file))
         (buffer-name (kvist--reload-buffer-name source-file)))
    (let ((buffer (compilation-start command 'compilation-mode (lambda (_mode) buffer-name))))
      (with-current-buffer buffer
        (setq-local kvist--reload-last-event nil)
        (add-hook 'compilation-filter-hook #'kvist--reload-compilation-filter nil t)))
    (message "Started Kvist reload session in %s" buffer-name)))

;;;###autoload
(defun kvist-reload-watch-start ()
  "Start a watched long-running `kvist dev --reload --watch' session."
  (interactive)
  (save-buffer)
  (let* ((source-file (kvist--reload-source-file))
         (default-directory (file-name-as-directory (kvist--project-root source-file)))
         (command (kvist--reload-command source-file t))
         (buffer-name (kvist--reload-buffer-name source-file)))
    (let ((buffer (compilation-start command 'compilation-mode (lambda (_mode) buffer-name))))
      (with-current-buffer buffer
        (setq-local kvist--reload-last-event nil)
        (add-hook 'compilation-filter-hook #'kvist--reload-compilation-filter nil t)))
    (message "Started watched Kvist reload session in %s" buffer-name)))

;;;###autoload
(defun kvist-reload-rebuild ()
  "Rebuild the reloadable module for the current Kvist buffer."
  (interactive)
  (let ((result (kvist--reload-rebuild-result)))
    (message "Kvist reload rebuild %s (module: %s)"
             (if (alist-get 'ok result) "ok" "failed")
             (or (alist-get 'module_binary result) "<unknown>"))))

(defun kvist-completion-at-point ()
  "Complete Kvist special forms and symbols in the current file."
  (when-let ((bounds (kvist--completion-bounds)))
    (let* ((identifier (kvist--identifier-at-point))
           (qualified (kvist--package-prefix identifier))
           ;; One tooling request supplies both candidates and annotations.
           ;; The previous implementation performed the same native lookup
           ;; twice for every TAB press.
           (symbols (kvist--completion-symbols identifier))
           (metadata (kvist--completion-metadata identifier symbols t))
           (candidates (delete-dups
                        (append (kvist--completion-candidates symbols t)
                                (unless (kvist--package-prefix identifier)
                                  kvist-completion-builtins)))))
      (list (car bounds)
            (cdr bounds)
            (kvist--completion-table
             candidates
             metadata)
            :exit-function #'kvist--completion-exit
            :exclusive (if qualified 'yes 'no)))))

(defun kvist--company-completion-available-p ()
  "Return non-nil when Company can provide Kvist's popup UI."
  (or (featurep 'company) (require 'company nil t)))

(defun kvist--raw-completion-prefix ()
  "Return the exact source spelling of the completion prefix at point."
  (when-let ((bounds (kvist--completion-bounds)))
    (buffer-substring-no-properties (car bounds) (point))))

(defun kvist--company-backend (command &optional arg &rest _ignored)
  "Company backend for one explicitly fetched Kvist completion set."
  (pcase command
    ('prefix
     (and kvist--company-completion-candidates
          (kvist--raw-completion-prefix)))
    ('candidates
     (all-completions arg kvist--company-completion-candidates))
    ('annotation
     (when-let ((entry (assoc arg kvist--company-completion-metadata)))
       (format "  %s" (cdr entry))))
    ('meta
     (cdr (assoc arg kvist--company-completion-metadata)))
    ('sorted t)
    ('no-cache t)
    ('post-completion
     (kvist--completion-exit arg 'finished))))

(defun kvist-complete-at-point ()
  "Explicitly complete Kvist symbols at point."
  (interactive)
  (let ((kvist--manual-completion-request t))
    (cond
     ;; Corfu implements the standard completion-in-region UI, so the generic
     ;; entry point already produces its popup.
     ((bound-and-true-p corfu-mode)
      (completion-at-point))
     ;; Company has a separate manual entry point.  Prefer it whenever the
     ;; package is available, even if global Company has not yet enabled this
     ;; particular source or REPL buffer.  Once selected, never silently fall
     ;; through to *Completions*: that was the source of seemingly random UI.
     ((kvist--company-completion-available-p)
      (unless (bound-and-true-p company-mode)
        (company-mode 1))
      ;; Fetch explicitly, then give Company a self-contained backend.  Do not
      ;; bridge through company-capf: it caches passive CAPF results by point
      ;; and modification tick, which made `arr. TAB' reuse the empty result
      ;; produced just after typing the dot.  Space/backspace only appeared to
      ;; fix it because it changed that tick.
      (let* ((identifier (kvist--identifier-at-point))
             (symbols (kvist--completion-symbols identifier)))
        (setq kvist--company-completion-candidates
              (kvist--completion-candidates symbols t))
        (setq kvist--company-completion-metadata
              (kvist--completion-metadata identifier symbols t))
        (if kvist--company-completion-candidates
            (condition-case err
                (company-begin-backend 'kvist--company-backend)
              (error
               (message "Kvist Company completion failed: %s"
                        (error-message-string err))))
          (message "No Kvist completions for %s" identifier))))
     ;; No popup frontend is installed; use Emacs's portable fallback.
     (t
      (completion-at-point)))))

(defun kvist-indent-or-complete ()
  "Indent normally, or complete an explicit package member prefix.

Qualified input such as `arr.' is unambiguously a completion request.  All
other TAB use delegates to the Clojure-derived indentation command, including
its ordinary indent-then-complete behavior."
  (interactive)
  (if (kvist--package-prefix (kvist--identifier-at-point))
      (kvist-complete-at-point)
    (indent-for-tab-command)))

(defun kvist--post-self-insert-auto-import ()
  "Auto-import canonical Kvist packages after typing a qualified prefix."
  (when (memq last-command-event '(?/ ?.))
    ;; A newly typed qualifier starts a new, deliberately TAB-driven request.
    (setq kvist--qualified-completion-cache nil))
  (when (and (memq last-command-event '(?/ ?.))
             (not (nth 3 (syntax-ppss)))
             (not (nth 4 (syntax-ppss))))
    (kvist--maybe-auto-import-qualified-symbol)))

(defun kvist--disable-idle-company-completion ()
  "Keep Kvist completion explicitly TAB-driven in the current buffer."
  (setq-local company-idle-delay nil))

;;;###autoload
(define-derived-mode kvist-mode clojure-mode "Kvist"
  "Major mode for editing Kvist source files."
  :syntax-table kvist-mode-syntax-table
  (set-syntax-table kvist-mode-syntax-table)
  (setq-local clojure-indent-style 'align-arguments)
  (setq-local tab-always-indent 'complete)
  ;; Kvist package completion is deliberately TAB-driven.  In particular,
  ;; prevent Company's idle timer from beginning an empty session on `.'.
  ;; `company-manual-begin' temporarily overrides this for explicit requests.
  (kvist--disable-idle-company-completion)
  (setq-local lisp-body-indent kvist-indent-offset)
  (setq-local indent-tabs-mode nil)
  (setq-local comment-start ";;")
  (setq-local comment-start-skip
              "\\(\\(^\\|[^\\\\\n]\\)\\(\\\\\\\\\\)*\\)\\(;+\\|#|\\) *")
  (add-hook 'xref-backend-functions #'kvist--xref-backend nil t)
  (add-hook 'completion-at-point-functions #'kvist-completion-at-point nil t)
  (add-hook 'eldoc-documentation-functions #'kvist-eldoc-function nil t)
  (add-hook 'post-self-insert-hook #'kvist--post-self-insert-auto-import nil t)
  (font-lock-add-keywords nil kvist-font-lock-keywords)
  (kvist--setup-indentation))

;; `load-file' updates definitions without re-running major-mode setup.  Apply
;; the TAB-only policy to already-open source and REPL buffers as well.
(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when (derived-mode-p 'kvist-mode)
      (kvist--disable-idle-company-completion))))

(define-key kvist-mode-map (kbd "M-.") #'xref-find-definitions)
(define-key kvist-mode-map (kbd "M-?") #'xref-find-references)
(define-key kvist-mode-map (kbd "C-c g u") #'kvist-find-usages)
(define-key kvist-mode-map (kbd "C-c g r") #'kvist-show-requirements)
(define-key kvist-mode-map (kbd "C-c g p") #'kvist-show-package-context)
(define-key kvist-mode-map (kbd "C-c g l") #'kvist-show-local-lifetimes)
(define-key kvist-mode-map (kbd "TAB") #'kvist-indent-or-complete)
(define-key kvist-mode-map (kbd "<tab>") #'kvist-indent-or-complete)
(define-key kvist-mode-map (kbd "RET") #'newline-and-indent)
(define-key kvist-mode-map (kbd "C-c C-.") #'kvist-doc-at-point)
(define-key kvist-mode-map (kbd "C-c C-d") #'kvist-doc-at-point)
(define-key kvist-mode-map (kbd "C-c r s") #'kvist-reload-start)
(define-key kvist-mode-map (kbd "C-c r w") #'kvist-reload-watch-start)
(define-key kvist-mode-map (kbd "C-c r r") #'kvist-reload-rebuild)
(define-key kvist-mode-map (kbd "C-c r p") #'kvist-reload-show-paths)
(define-key kvist-mode-map kvist-doc-keybinding #'kvist-doc-at-point)

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.kvist\\'" . kvist-mode))

(provide 'kvist-mode)

;;; kvist-mode.el ends here
