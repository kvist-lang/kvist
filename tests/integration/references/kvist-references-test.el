;;; kvist-references-test.el --- Reference integration tests -*- lexical-binding: t; -*-
(require 'ert)
;; Keep the test runnable with -Q, just like test_tooling.sh.
(unless (require 'clojure-mode nil t)
  (defvar clojure-mode-map (make-sparse-keymap))
  (define-derived-mode clojure-mode prog-mode "Clojure")
  (defun clojure--put-indentation-spec (&rest _args) nil)
  (provide 'clojure-mode))
(require 'kvist-eval)
(setq kvist-command (getenv "KVIST_REFERENCE_CLI"))

(ert-deftest kvist-reference-keybindings ()
  (with-temp-buffer
    (kvist-mode)
    (should (eq (key-binding (kbd "M-?")) #'xref-find-references))
    (should (eq (key-binding (kbd "C-c g u")) #'kvist-find-usages))
    (should (eq (key-binding (kbd "C-c g r")) #'kvist-show-requirements))
    (should (eq (key-binding (kbd "C-c g c")) #'kvist-show-calls))
    (kvist-eval-mode 1)
    (should (eq (key-binding (kbd "C-c g u")) #'kvist-find-usages))
    (should (eq (key-binding (kbd "C-c g r")) #'kvist-show-requirements))
    (should (eq (key-binding (kbd "C-c g c")) #'kvist-show-calls))
    (should (eq (key-binding (kbd "C-c g g")) #'kvist-expand-form-at-point))))

(ert-deftest kvist-references-unsaved-local-symbol-and-utf8-location ()
  (let* ((dir (make-temp-file "kvist-references-emacs-" t))
         (file (expand-file-name "main.kvist" dir))
         (source "(package main)\n(def answer 1)\n(defn run [answer: int]\n  (println \"æ\" answer))\n(defn main [] (println answer))\n")
         buffer)
    (unwind-protect
        (progn
          (with-temp-file file (insert source))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (goto-char (point-min))
            (search-forward "[answer")
            (let* ((refs (xref-backend-references 'kvist "answer"))
                   (location (xref-item-location (car refs))))
              (should (= (length refs) 1))
              (should (equal (xref-file-location-file location) file))
              (should (= (xref-file-location-line location) 4))
              (should (= (xref-file-location-column location) 15)))
            ;; Query a global from a narrowed, unsaved buffer.  Search position
            ;; is still relative to the whole source; no temporary path leaks.
            (goto-char (point-max))
            (insert "(println answer)\n")
            (goto-char (point-min))
            (search-forward "(def answer")
            (narrow-to-region (line-beginning-position) (line-end-position))
            (let ((refs (xref-backend-references 'kvist "answer")))
              (should (= (length refs) 2))
              (should (equal (mapcar (lambda (ref)
                                      (xref-file-location-line (xref-item-location ref))) refs)
                             '(5 6)))
              (dolist (ref refs)
                (should (equal (xref-file-location-file (xref-item-location ref)) file))))
            (widen)
            (should (buffer-modified-p))
            (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string)) source))
            (should-not (directory-files dir nil "\\.kvist-symbols-"))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-references-qualified-symbol-at-point ()
  (let* ((dir (make-temp-file "kvist-references-import-" t))
         (file (expand-file-name "main.kvist" dir))
         (lib-dir (expand-file-name "lib" dir))
         (lib-file (expand-file-name "lib.kvist" lib-dir))
         buffer)
    (unwind-protect
        (progn
          (make-directory lib-dir)
          (with-temp-file lib-file
            (insert "(package lib)\n(def answer 42)\n(defn value [] answer)\n"))
          (with-temp-file file
            (insert "(package main)\n(import service \"lib\")\n(defn main [] (println service.answer))\n"))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (goto-char (point-min))
            (search-forward "service.answer")
            (let ((refs (xref-backend-references 'kvist (kvist--identifier-at-point))))
              (should (= (length refs) 2))
              (should (file-equal-p (xref-file-location-file (xref-item-location (car refs)))
                                   lib-file))
              (should (= (xref-file-location-line (xref-item-location (car refs))) 3))
              (should (equal (xref-file-location-file (xref-item-location (cadr refs))) file)))
            (should-not (find-buffer-visiting lib-file))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-editor-queries-use-the-entire-unsaved-buffer-at-its-real-path ()
  (let* ((dir (make-temp-file "kvist-editor-overlay-" t))
         (file (expand-file-name "main.kvist" dir))
         (other (expand-file-name "other.kvist" dir)))
    (unwind-protect
        (progn
          (with-temp-file file (insert "(package widgets)\n(defn stale [] -> int 1)\n"))
          (with-temp-file other (insert "(package widgets)\n(defn sibling [] -> int 2)\n"))
          (with-temp-buffer
            (kvist-mode)
            (setq buffer-file-name file)
            (insert-file-contents file)
            (cl-letf (((symbol-function 'kvist--live-tooling-symbols) (lambda (&rest _) nil)))
              (should (seq-find (lambda (s) (equal (plist-get s :name) "stale"))
                                (kvist--editor-symbols)))
              (goto-char (point-min))
              (search-forward "stale")
              (replace-match "fresh")
              (narrow-to-region (line-beginning-position) (point-max))
              (let ((kvist--manual-completion-request t))
                (should-not (kvist--completion-symbols "stale")))
              (should (equal (plist-get (car (kvist--complete-symbols "fre")) :file) file))
              (should (equal (plist-get (car (kvist--lookup-symbols "sibling")) :file) other))
              (should (equal (plist-get (car (kvist--xref-symbols "fresh")) :line) 2))
              (should (string-match-p (regexp-quote (concat file ":2"))
                                      (kvist--doc-text "fresh")))
              (should-not (seq-find (lambda (s) (equal (plist-get s :name) "stale"))
                                    (kvist--editor-symbols)))
              (should (kvist--complete-symbols "stale" file))
              (should-not (directory-files dir nil "\\.kvist-symbols-")))))
      (delete-directory dir t))))

(ert-deftest kvist-xref-identifier-completion-keeps-source-context ()
  (with-temp-buffer
    (kvist-mode)
    (let* ((source (current-buffer))
           (table (xref-backend-identifier-completion-table 'kvist)))
      ;; Completion runs in the minibuffer, while symbols belong to the source.
      (with-temp-buffer
        (cl-letf (((symbol-function 'kvist--editor-symbols)
                   (lambda (&optional _file)
                     (should (eq (current-buffer) source))
                     '((:name "target") (:name "target-other") (:name "lib.target")))))
          (should (equal (sort (all-completions "target" table) #'string<)
                         '("target" "target-other"))))))))

(ert-deftest kvist-find-usages-interactive-command-paths ()
  (let* ((dir (make-temp-file "kvist-references-interactive-" t))
         (file (expand-file-name "main.kvist" dir))
         (source "(package main)\n(def answer 1)\n(defn run [answer: int]\n  (println answer))\n(defn main [] (run answer))\n")
         buffer)
    (unwind-protect
        (progn
          (with-temp-file file (insert source))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (kvist-eval-mode 1)
            (goto-char (point-min))
            (search-forward "[answer")
            (let* ((this-command (key-binding (kbd "C-c g u")))
                   (xref-prompt-for-identifier t)
                   (current-prefix-arg nil)
                   displayed
                   (xref-show-xrefs-function
                    (lambda (fetcher _action) (setq displayed (funcall fetcher)))))
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (&rest _) (ert-fail "At-point usages must not prompt"))))
                (call-interactively this-command))
              (should (= (length displayed) 1))
              (should (= (xref-file-location-line (xref-item-location (car displayed))) 4)))
            ;; Exercise M-? with Emacs' default prompting policy, plus the
            ;; Kvist prefix and no-symbol prompts, using real CLI completion.
            (dolist (case (list (list (key-binding (kbd "M-?")) nil nil)
                                (list #'kvist-find-usages '(4) nil)
                                (list #'kvist-find-usages nil t)))
              (when (nth 2 case) (goto-char (point-max)))
              (let* ((this-command (car case))
                     (xref-prompt-for-identifier (default-value 'xref-prompt-for-identifier))
                     (current-prefix-arg (nth 1 case))
                     prompted displayed
                     (xref-show-xrefs-function
                      (lambda (fetcher _action) (setq displayed (funcall fetcher)))))
                (cl-letf (((symbol-function 'completing-read)
                           (lambda (_prompt table &rest _args)
                             (setq prompted t)
                             (should (member "run" (all-completions "ru" table)))
                             "run")))
                  (call-interactively this-command))
                (should prompted)
                (should (= (length displayed) 1))
                (should (= (xref-file-location-line (xref-item-location (car displayed))) 5))))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-references-expand-project-root-under-home ()
  (let* ((dir (make-temp-file (expand-file-name ".kvist-xref-root-test-" "~") t))
         (file (expand-file-name "main.kvist" dir))
         buffer)
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name ".git" dir))
          (with-temp-file file
            (insert "(package main)\n(def answer 1)\n(defn main [] (println answer))\n"))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (goto-char (point-min))
            (search-forward "(def answer")
            ;; locate-dominating-file abbreviates home paths to ~/..., while
            ;; subprocess arguments must contain the actual directory name.
            (should (string-prefix-p "~/" (locate-dominating-file dir ".git")))
            (should (equal (kvist--project-root file) (file-name-as-directory dir)))
            (let* ((this-command #'kvist-find-usages)
                   (current-prefix-arg nil)
                   displayed
                   (xref-show-xrefs-function
                    (lambda (fetcher _action) (setq displayed (funcall fetcher)))))
              (call-interactively #'kvist-find-usages)
              (should (= (length displayed) 1))
              (should (= (xref-file-location-line (xref-item-location (car displayed))) 3)))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-requirements-unsaved-declaration-and-file ()
  (let* ((dir (make-temp-file "kvist-requirements-" t))
         (file (expand-file-name "main.kvist" dir))
         (source (concat "(package sample)\n\n"
                         "(defn zero-count [xs: $C] -> int (let [[_ ok] (first xs)] (if ok 1 0)))\n"))
         buffer refresh displayed)
    (unwind-protect
        (progn
          (with-temp-file file (insert source))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (kvist-eval-mode 1)
            (goto-char (point-max))
            (insert "(def label \"å\") (defn next-count [xs: $S] -> int (let [[_ ok] (first xs)] (if ok 2 1)))\n")
            (search-backward "if ok 2")
            (let ((xref-show-xrefs-function
                   (lambda (fetcher _action)
                     (setq refresh fetcher displayed (funcall fetcher))))
                  (current-prefix-arg nil))
              (save-restriction
                (narrow-to-region (line-beginning-position) (line-end-position))
                (call-interactively (key-binding (kbd "C-c g r")))
                (should (buffer-narrowed-p)))
              (should (= (length displayed) 1))
              (should (string-match-p "next-count.*S requires Reducible (inferred via first -> Reducible)"
                                      (xref-item-summary (car displayed))))
              (let ((location (xref-item-location (car displayed))))
                (should (file-equal-p (xref-file-location-file location) file))
                (should (= (xref-file-location-line location) 4))
                (should (= (xref-file-location-column location)
                           (length "(def label \"å\") (defn next-count [xs: $S] -> int (let [[_ ok] ("))))
              ;; The xref buffer refreshes from the original source, even
              ;; after point moves to a different declaration there.
              (search-backward "next-count")
              (replace-match "renamed")
              (goto-char (point-min))
              (with-temp-buffer
                (should (string-match-p "renamed" (xref-item-summary (car (funcall refresh))))))
              (should-error (kvist-show-requirements) :type 'user-error)
              (let ((current-prefix-arg '(4)))
                (call-interactively #'kvist-show-requirements))
              (should (= (length displayed) 2))
              (goto-char (point-max))
              (kvist-show-requirements)
              (should (= (length displayed) 2))
              (insert ")")
              (should-error (kvist-show-requirements) :type 'user-error)
              (should (buffer-modified-p))
              (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string)) source))
              (should-not (directory-files dir nil "\\.kvist-symbols-")))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-calls-use-compiler-rows-for-the-current-buffer ()
  (let* ((dir (make-temp-file "kvist-calls-" t))
         (file (expand-file-name "main.kvist" dir))
         (lib (expand-file-name "lib/group.kvist" dir))
         (source (concat "(package main)\n(import l \"lib\")\n"
                         "(defn current [item: l.Rows] (let [[v ok] (l.select 3)] (println ok v.n)))\n"
                         "(defn other [] (let [[v ok] (l.numeric 4)] (println ok v.n)))\n"))
         buffer refresh displayed)
    (unwind-protect
        (progn
          (make-directory (file-name-directory lib))
          (with-temp-file lib
            (insert "(package lib)\n"
                    "(defstruct Rows [n: int])\n(defstruct More [n: int])\n"
                    "(def tag \"æ\") (defn- by-id [x: int] -> [rows: Rows ok: bool] (return (Rows x) true))\n"
                    "(defn- by-rows [x: Rows] -> [rows: More ok: bool] (return (More x.n) true))\n"
                    "(def select (overload by-id by-rows))\n"
                    "(defn- by-long [x: i64] -> [rows: More ok: bool] (return (More (int x)) true))\n"
                    "(def numeric (overload by-id by-long))\n"))
          (with-temp-file file (insert source))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (goto-char (point-min))
            (search-forward "l.select")
            (let ((xref-show-xrefs-function
                   (lambda (fetcher _action)
                     (setq refresh fetcher displayed (funcall fetcher)))))
              (save-restriction
                (narrow-to-region (line-beginning-position) (line-end-position))
                (call-interactively (key-binding (kbd "C-c g c")))
                (should (buffer-narrowed-p)))
              (should (= (length displayed) 2))
              (should (string-match-p "l\\.select  group  select  resolved by Odin"
                                      (xref-item-summary (car displayed))))
              (should (string-match-p "l\\.select  signature  by-id  .*Rows.*bool"
                                      (xref-item-summary (cadr displayed))))
              (let ((loc (xref-item-location (cadr displayed))))
                (should (file-equal-p (xref-file-location-file loc) lib))
                (should (= (xref-file-location-line loc) 4))
                (should (= (xref-file-location-column loc) (length "(def tag \"æ\") (defn- "))))
              (search-forward " 3")
              (replace-match " item")
              (goto-char (point-min))
              (with-temp-buffer (setq displayed (funcall refresh)))
              (should (= (length displayed) 2))
              (should (string-match-p "signature  by-rows  .*More.*bool"
                                      (xref-item-summary (cadr displayed))))
              (should (= (xref-file-location-line (xref-item-location (cadr displayed))) 5))
              ;; Number literals alone cannot distinguish int from i64.
              (kvist-show-calls t)
              (should (= (length displayed) 3))
              (should (string-match-p "l\\.numeric  group  numeric  resolved by Odin"
                                      (xref-item-summary (car (last displayed)))))
              (should-not (find-buffer-visiting lib))
              (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string)) source)))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-lifetimes-unsaved-shadowing-and-utf8 ()
  (let* ((dir (make-temp-file "kvist-local-lifetime-" t))
         (file (expand-file-name "main.kvist" dir))
         (source "(package sample)\n(defn other [s: []int] -> int (let [q s] (len q)))\n")
         buffer refresh displayed)
    (unwind-protect
        (progn
          (with-temp-file file (insert source))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (should (eq (key-binding (kbd "C-c g l")) #'kvist-show-local-lifetimes))
            (kvist-eval-mode 1)
            (goto-char (point-max))
            (insert "(defn views [x: []int y: []int] -> int\n"
                    "  (let [v x]\n"
                    "    (let [v v] (println \"å\") (set! v y) (println v))\n"
                    "    (len v)))\n")
            (search-backward "set!")
            (let ((xref-show-xrefs-function
                   (lambda (fetcher _action)
                     (setq refresh fetcher displayed (funcall fetcher)))))
              (call-interactively (key-binding (kbd "C-c g l")))
              (should (equal (length displayed) 6))
              (let ((row (nth 3 displayed)))
                (should (equal (xref-item-summary row) "views  v (5:11)  reassign  y"))
                (should (= (xref-file-location-line (xref-item-location row)) 5))
                (should (= (xref-file-location-column (xref-item-location row))
                           (length "    (let [v v] (println \"å\") (set! v "))))
              (search-forward "v y")
              (replace-match "v x")
              (with-temp-buffer
                (should (equal (xref-item-summary (nth 3 (funcall refresh)))
                               "views  v (5:11)  reassign  x")))
              (kvist-show-local-lifetimes t)
              (should (equal (length displayed) 8))
              (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string)) source)))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-lifetimes-refreshes-guards-and-exits-from-unsaved-source ()
  (let* ((dir (make-temp-file "kvist-local-guards-" t))
         (file (expand-file-name "main.kvist" dir))
         (source "(package sample)\n")
         buffer refresh displayed)
    (unwind-protect
        (progn
          (with-temp-file file (insert source))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (goto-char (point-max))
            (insert "(defn step [accept: bool allow: bool] -> [dynamic]int\n"
                    "  (let [buf (make [dynamic]int 1)]\n"
                    "    (when accept (return buf)))\n"
                    "  (make [dynamic]int 2))\n")
            (search-backward "when accept")
            (let ((xref-show-xrefs-function
                   (lambda (fetcher _action)
                     (setq refresh fetcher displayed (funcall fetcher)))))
              (kvist-show-local-lifetimes nil)
              (should (equal (xref-item-summary (car displayed))
                             "step  buf (3:9)  cleanup-needed  Always on Fallthrough (Synthetic) [accept at 4:11 false]"))
              (should (equal (xref-item-summary (car (last displayed)))
                             "step  buf (3:9)  transfer  Return [accept at 4:11 true]"))
              (search-forward "accept")
              (replace-match "allow")
              (let* ((updated (with-temp-buffer (funcall refresh)))
                     (transfer (car (last updated)))
                     (location (xref-item-location transfer)))
                (should (equal (xref-item-summary (car updated))
                               "step  buf (3:9)  cleanup-needed  Always on Fallthrough (Synthetic) [allow at 4:11 false]"))
                (should (equal (xref-item-summary transfer)
                               "step  buf (3:9)  transfer  Return [allow at 4:11 true]"))
                (should (= (xref-file-location-line location) 4))
                (should (= (xref-file-location-column location)
                           (length "    (when allow (return "))))
              (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string)) source)))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-requirements-imported-evidence-and-utf8 ()
  (let* ((dir (make-temp-file "kvist-requirements-import-" t))
         (target (expand-file-name "lib.kvist" dir)))
    (unwind-protect
        (with-temp-buffer
          (kvist-mode)
          (with-temp-file target (insert "(def label \"å\") (defprotocol Printable)\n"))
          (insert "(defn pick []) (defn pick [])")
          (goto-char (point-max))
          (let* ((output (concat "file\tline\tcolumn\tdeclaration\tkind\tsubject\tprotocol\t"
                                 "target_file\ttarget_line\ttarget_column\tdetail\n"
                                 "a.kvist\t1\t7\tpick\tdeclared\tT\tOther\tlib.kvist\t1\t1\t\n"
                                 "a.kvist\t1\t22\tpick\tinferred\tV\tPrintable\tlib.kvist\t1\t"
                                 (number-to-string (1+ (string-bytes "(def label \"å\") ")))
                                 "\tpick -> Printable.print-to\n"))
                 (refs (kvist--parse-requirements output dir (kvist--requirement-form-bounds)))
                 (location (xref-item-location (car refs))))
            (should (= (length refs) 1))
            (should (string-match-p "pick.*V requires Printable (inferred via Printable.print-to)"
                                    (xref-item-summary (car refs))))
            (should (equal (xref-file-location-file location) target))
            (should (= (xref-file-location-column location) (length "(def label \"å\") ")))
            (should-not (find-buffer-visiting target))))
      (delete-directory dir t))))

(ert-deftest kvist-inspects-directory-imports-and-unsaved-source-together ()
  (let* ((dir (make-temp-file "kvist-package-context-" t))
         (file (expand-file-name "rows.kvist" dir))
         (sibling (expand-file-name "core.kvist" dir))
         buffer refresh displayed)
    (unwind-protect
        (progn
          (with-temp-file sibling (insert "(package rows)\n(import arr \"kvist:arr\")\n"))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (insert "(package rows)\n(defstruct Row [deps: [dynamic]string])\n"
                    "(defn deps [] -> [dynamic]string (make [dynamic]string))\n"
                    "(defn rows [] -> [dynamic]Row (let [out (make [dynamic]Row)]\n"
                    "  (arr.push! out (Row :deps (deps))) out))\n")
            (let ((xref-show-xrefs-function
                   (lambda (fetcher _action)
                     (setq refresh fetcher displayed (funcall fetcher)))))
              (should-not kvist-directory-inspection-mode)
              (call-interactively (key-binding (kbd "C-c g p")))
              (should (equal (xref-item-summary (car (last displayed)))
                             "excluded  rows  (import arr \"kvist:arr\")"))
              (kvist-directory-inspection-mode 1)
              (let* ((updated (with-temp-buffer (funcall refresh)))
                     (row (nth 1 updated))
                     (location (xref-item-location row)))
                (should (equal (xref-item-summary row) "directory  rows  (import arr \"kvist:arr\")"))
                (should (= (xref-file-location-line location) 2))
                (should (file-equal-p (xref-file-location-file location) sibling)))
              (kvist-show-local-lifetimes t)
              (should (seq-some (lambda (x) (string-match-p "invalidate" (xref-item-summary x)))
                                displayed))
              (kvist-show-calls t)
              (let ((call (seq-find (lambda (x) (string-match-p "deps  direct  deps" (xref-item-summary x)))
                                    displayed)))
                (should call)
                (should (= (xref-file-location-line (xref-item-location call)) 3)))
              (should-not (file-exists-p file))
              (should-not (find-buffer-visiting sibling)))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-lifetimes-traces-loop-origins-to-directory-consumer ()
  (let* ((dir (make-temp-file "kvist-loop-" t))
         (file (expand-file-name "items.kvist" dir))
         (sibling (expand-file-name "consumer.kvist" dir))
         buffer refresh displayed)
    (unwind-protect
        (progn
          (with-temp-file sibling
            (insert "(package screen) (defn accept [x: [dynamic]int] (delete x))"))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (insert "(package screen)\n(defn pending [steps: []int]\n"
                    "  (let [current (make [dynamic]int 1)]\n"
                    "    (for [step steps]\n"
                    "      (let [next (make [dynamic]int step)]\n"
                    "        (delete current)\n"
                    "        (set! current next)))\n"
                    "    (accept current)))\n")
            (search-backward "accept")
            (let ((xref-show-xrefs-function
                   (lambda (fetcher _action)
                     (setq refresh fetcher displayed (funcall fetcher)))))
              (kvist-show-local-lifetimes nil)
              (should (seq-some (lambda (x) (string-match-p "KVO002" (xref-item-summary x)))
                                displayed))
              (kvist-directory-inspection-mode 1)
              (let* ((updated (with-temp-buffer (funcall refresh)))
                     (transfer (car (last updated)))
                     (location (xref-item-location transfer)))
                (should (equal (xref-item-summary transfer)
                               "pending  current (3:9)  transfer  Transfer to accept at 8:6 (from 3:17 or 5:18 via 7:23)"))
                (should (= (xref-file-location-line location) 8))
                (should (= (xref-file-location-column location) 12))
                (should-not (file-exists-p file))))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest kvist-match-navigation-distinguishes-keyword-capture-and-global ()
  (let* ((dir (make-temp-file "kvist-match-xref-" t))
         (file (expand-file-name "main.kvist" dir))
         (source "(package main)\n(def city \"other\")\n")
         (prefix "    (Event :arrived (Parcel :note \"å\" :city ")
         buffer)
    (unwind-protect
        (progn
          (with-temp-file file (insert source))
          (setq buffer (find-file-noselect file))
          (with-current-buffer buffer
            (kvist-mode)
            (goto-char (point-max))
            (insert "(defstruct Parcel [city: string note: string])\n"
                    "(defunion Event [arrived: Parcel])\n"
                    "(defn destination [event: Event] -> string\n"
                    "  (match event\n" prefix "city)) city\n"
                    "    _ city))\n")
            (search-backward ")) city")
            (forward-char 3)
            (save-restriction
              (narrow-to-region (line-beginning-position) (line-end-position))
              (let* ((refs (xref-backend-definitions 'kvist "city"))
                     (location (xref-item-location (car refs))))
                (should (= (length refs) 1))
                (should (equal (xref-item-summary (car refs)) "local city"))
                (should (file-equal-p (xref-file-location-file location) file))
                (should (= (xref-file-location-line location) 7))
                (should (= (xref-file-location-column location) (length prefix)))))
            (search-backward ":city")
            (let* ((refs (xref-backend-definitions 'kvist (kvist--identifier-at-point)))
                   (location (xref-item-location (car refs))))
              (should (= (length refs) 1))
              (should (equal (xref-item-summary (car refs)) "field city"))
              (should (= (xref-file-location-line location) 3))
              (should (= (xref-file-location-column location) (length "(defstruct Parcel ["))))
            (search-backward "city:")
            (let ((uses (xref-backend-references 'kvist "city")))
              (should (= (length uses) 1))
              (should (= (xref-file-location-column (xref-item-location (car uses)))
                         (string-match ":city" prefix))))
            (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string)) source))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-directory dir t))))
