"""Source-reference regressions against the real CLI (no compiler execution)."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

CLI = str(Path(os.environ.get('KVIST_REFERENCE_CLI', './kvist')).resolve())


class ReferencesTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='kvist-references-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        (self.root / '.git').write_text('')
        self.main = self.write('main.kvist', '''(package main)
(import service "lib")
(def answer 1)
(defn run [answer: int]
  (println answer)
  (let [answer (+ answer 1)]
    (println answer))
  (println answer))
(defn main []
  (println answer service.answer service/answer "answer")
  ;; answer service.answer
  #_(println answer)
  '(answer service.answer)
  (println (+ answer answer)))
''')
        self.lib = self.write('lib/lib.kvist', '''(package lib)
(def answer 42)
(defn value [] answer)
''')
        self.write('other/main.kvist', '''(package main)
(import renamed "../lib")
(import "../lib" :refer [answer] :as service)
(defn other [] (println renamed.answer answer))
''')
        self.write('unrelated/unrelated.kvist', '''(package unrelated)
(def answer 0)
(defn main [] answer)
''')
        self.write('.worktrees/ignored/main.kvist', '(package main) (println answer)')
        self.write('build/main.kvist', '(package main) (println answer)')
        self.write('broken.kvist', '(package main) (defn incomplete [')

    def write(self, name, source):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source)
        return path

    def query(self, identifier, *args, file=None, command='references'):
        result = subprocess.run([CLI, command, str(file or self.main), identifier, *args],
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return [tuple(row.split('\t', 2)) for row in result.stdout.splitlines()]

    def locations(self, rows):
        return [row[0].removeprefix(str(self.root) + '/') for row in rows]

    def test_match_scopes_separate_captures_from_subject_and_other_arms(self):
        self.main.write_text('''(package main)
(def text "global")
(defunion Reply [ok: string error: int])
(defn summarize [text: Reply] -> string
  (match text
    (Reply :ok text) (let [a text text "inner"] (str text a))
    (Reply :error text) (str text)
    _ (str text)))
(defn shadow [match: $F] (match text (Reply :ok text) text))
''')
        self.assertEqual(self.locations(self.query('text')), ['main.kvist:9:33', 'main.kvist:9:49', 'main.kvist:9:55'])
        for line, column, use_sites in [
                (4, 18, [(5, 10), (8, 12)]),
                (6, 16, [(6, 30)]),
                (6, 35, [(6, 54)]),
                (7, 19, [(7, 30)])]:
            uses = self.query('text', '--line', str(line), '--column', str(column))
            self.assertEqual(self.locations(uses), [f'main.kvist:{n}:{c}' for n, c in use_sites])
            for n, c in use_sites:
                self.assertEqual(self.query('text', '--line', str(n), '--column', str(c), command='xref'),
                                 [(f'{self.main}:{line}:{column}', 'local', 'text')])

    def test_match_member_navigation_follows_aliases_and_preserves_utf8_offsets(self):
        self.lib.write_text('''(package lib)
(defstruct Row [city: string])
(defstruct Parcel [city: string row: Row])
(defunion Event [arrived: Parcel])
''')
        self.write('api/api.kvist', '(package api) (import src "../lib") (def Arrival src.Event)')
        self.write('imports.kvist', '(package main) (import "lib" :as m :refer [Row])')
        source = '''(package main)
(import api "api")
(def Event api.Arrival)
(def city "elsewhere")
(defn get [e: Event] -> string
  (match e
    (Event :arrived (m.Parcel :city "å" :row (Row :city city))) city
    _ city))
(defn make [] (Event :arrived (m.Parcel :city city :row (Row :city city))))
'''
        overlay = self.write('edit.tmp', source)
        self.main.write_text(source)
        for name, offset, line, column, kind in [
                ('arrived', 12, 4, 18, 'variant'), ('city', 31, 3, 20, 'field'),
                ('city', 52, 2, 17, 'field'), ('row', 42, 3, 33, 'field')]:
            position = ('--line', '7', '--column', str(offset))
            target = [(f'{self.lib}:{line}:{column}', kind, name)]
            self.assertEqual(self.query(':' + name, *position, command='xref'), target)
            uses = self.query(name, *position)
            self.assertEqual(uses, self.query(name, '--line', str(line), '--column', str(column), file=self.lib))
            self.assertEqual(len(uses), 2)
            self.assertEqual(self.locations(uses)[0], f'main.kvist:7:{offset}')
            self.assertEqual(uses[0][1], ':' + name)
        self.main.write_text('(package main)')
        here = ('--source', str(overlay), '--line', '7', '--column', '66')
        self.assertEqual(self.query('city', *here, command='xref'), [(f'{self.main}:7:58', 'local', 'city')])
        self.assertEqual(self.locations(self.query('city', *here)), ['main.kvist:7:66'])
        self.assertEqual(self.main.read_text(), '(package main)')

    def test_member_in_directory_package_without_anchor(self):
        self.main.write_text('(package main) (import p "parcels")')
        model = self.write('parcels/models.kvist', """(package parcels)
(defstruct Parcel [city: string])
(defunion Event [arrived: Parcel])
""")
        client = self.write('parcels/reader.kvist', """(package parcels)
(defn city [x: Event] -> string
  (match x (Event :arrived (Parcel :city city)) city _ ""))
""")
        self.assertEqual(self.query('city', '--line', '3', '--column', '36', file=client, command='xref'),
                         [(f'{model}:2:20', 'field', 'city')])

    def test_data_match_captures_exclude_keys_and_quoted_literals(self):
        self.main.write_text('''(package main)
(def x 3)
(defn read [v: Data]
  (match v
    (as all {'x (kind :vector [x & xs])}) (println x all xs)
    'x (println x)
    :else (println x)))
''')
        self.assertEqual(self.locations(self.query('x')), ['main.kvist:6:17', 'main.kvist:7:20'])
        self.assertEqual(self.locations(self.query('x', '--line', '5', '--column', '32')), ['main.kvist:5:52'])

    def test_globals_exclude_shadowed_bindings_and_noncode(self):
        rows = self.query('answer')
        self.assertEqual(self.locations(rows), ['main.kvist:10:12', 'main.kvist:14:15', 'main.kvist:14:22'])
        self.assertEqual([r[1] for r in rows], ['answer'] * 3)

    def test_local_parameter_and_nested_binding_are_distinct(self):
        rows = self.query('answer', '--line', '4', '--column', '12')
        self.assertEqual(self.locations(rows), ['main.kvist:5:12', 'main.kvist:6:19', 'main.kvist:8:12'])
        rows = self.query('answer', '--line', '6', '--column', '10')
        self.assertEqual(self.locations(rows), ['main.kvist:7:14'])
        self.assertEqual(rows, self.query('answer', '--line', '7', '--column', '18'))

    def test_import_aliases_and_referred_names_resolve_to_one_symbol(self):
        rows = self.query('service.answer')
        self.assertEqual(self.locations(rows), ['lib/lib.kvist:3:16', 'main.kvist:10:19',
                                                'main.kvist:10:34', 'other/main.kvist:4:25',
                                                'other/main.kvist:4:40'])
        self.assertEqual(rows, self.query('service/answer'))
        self.assertEqual(rows, self.query('answer', file=self.lib))
        self.assertEqual(rows, self.query('service.answer', '--line', '10', '--column', '21'))

    def test_root_and_usages_alias(self):
        self.assertEqual(self.query('answer'), self.query('answer', command='usages'))
        rows = self.query('service.answer', '--root', str(self.root / 'lib'))
        self.assertEqual(self.locations(rows), ['lib/lib.kvist:3:16', 'main.kvist:10:19', 'main.kvist:10:34'])

    def test_overlay_keeps_real_source_paths_and_does_not_save(self):
        overlay = self.write('overlay.tmp', self.main.read_text() + '(println answer)\n')
        rows = self.query('answer', '--source', str(overlay))
        self.assertEqual(self.locations(rows)[-1], 'main.kvist:15:10')
        self.assertNotIn('overlay.tmp', str(rows))
        self.assertEqual(len(self.query('answer')), 3)

    def test_no_matches_is_success_and_invalid_options_are_errors(self):
        self.assertEqual(self.query('never-used'), [])
        for args in [('--line', '4'), ('--column', '-1'), ('--root',), ('--unknown', 'x'),
                     ('--line', '1', '--column', '1')]:
            result = subprocess.run([CLI, 'references', str(self.main), 'answer', *args],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0, args)
            self.assertTrue(result.stderr)

    def test_conditional_binding_initializer_and_else_scope(self):
        self.main.write_text('''(package main)
(def answer 1)
(defn main []
  (if-let [[answer ok] (lookup answer)]
    (println answer)
    (println answer)))
''')
        self.assertEqual(self.locations(self.query('answer')), ['main.kvist:4:32'])
        self.assertEqual(self.locations(self.query('answer', '--line', '4', '--column', '13')),
                         ['main.kvist:5:14', 'main.kvist:6:14'])

    def test_destructuring_and_loop_scopes(self):
        self.main.write_text('''(package main)
(def answer 1)
(defn main []
  (let [[answer other] (values answer)] (println answer other))
  (for [answer (values answer)] (println answer))
  (println answer))
''')
        self.assertEqual(self.locations(self.query('answer')), ['main.kvist:4:32', 'main.kvist:5:24', 'main.kvist:6:12'])
        self.assertEqual(self.locations(self.query('answer', '--line', '4', '--column', '10')),
                         ['main.kvist:4:50'])
        self.assertEqual(self.locations(self.query('answer', '--line', '5', '--column', '9')),
                         ['main.kvist:5:42'])

    def test_qualified_query_at_point_accepts_emacs_slash_normalization(self):
        self.assertEqual(self.query('service.answer'),
                         self.query('service/answer', '--line', '10', '--column', '19'))

    def test_type_names_in_compact_annotations(self):
        self.main.write_text('''(package main)
(defstruct User [name: string])
(defstruct Group [users: []User])
(defn consume [one: ^User many: []User] -> User one)
(def user-map: map[string]User (make map[string]User))
''')
        self.assertEqual(self.locations(self.query('User')), ['main.kvist:3:28',
                         'main.kvist:4:22', 'main.kvist:4:35', 'main.kvist:4:44',
                         'main.kvist:5:27', 'main.kvist:5:49'])

    def test_macro_parameters_and_executable_unquotes(self):
        self.main.write_text('''(package main)
(def answer 1)
(defmacro wrap [answer] `(println ~answer))
(defn main [] (wrap answer))
''')
        self.assertEqual(self.locations(self.query('answer')), ['main.kvist:4:21'])
        self.assertEqual(self.locations(self.query('answer', '--line', '3', '--column', '17')),
                         ['main.kvist:3:36'])

    def test_different_package_next_to_anchor_is_independent(self):
        self.write('standalone.kvist', '(package standalone) (def answer 2) (println answer)')
        self.assertEqual(len(self.query('answer')), 3)

    def test_local_receiver_shadows_import_alias(self):
        self.main.write_text('''(package main)
(import service "lib")
(defn run [service: Service] (println service.answer))
(defn main [] (println service.answer))
''')
        self.assertEqual(self.locations(self.query('service.answer')),
                         ['lib/lib.kvist:3:16', 'main.kvist:4:24',
                          'other/main.kvist:4:25', 'other/main.kvist:4:40'])
        self.assertEqual(self.locations(self.query('service', '--line', '3', '--column', '12')),
                         ['main.kvist:3:39'])

    def test_imports_are_available_in_sibling_package_files(self):
        self.write('helpers.kvist', '(package main) (defn helper [] service.answer)')
        self.assertEqual(self.locations(self.query('service.answer'))[0], 'helpers.kvist:1:32')

    def test_protocol_signatures_and_references_preserve_source_declarations(self):
        self.lib.write_text('''(package lib)
(def amount 42)
(defprotocol Sized
  (size [amount: $Self] -> int (overload size-default))
  (empty? [x: $Self] -> bool))
(defn size-default [x: int] -> int x)
(def Group (experimental-protocol :explicit size))
(defprotocol Label (label [x: $Self] -> string))
''')
        self.main.write_text('''(package main)
(import "lib" :as api :refer [size])
(defn run [size: int] (println size))
(defn main [] (println (size 1) (api.size 1)))
''')
        rows = self.query('size', '--line', '4', '--column', '4', file=self.lib)
        self.assertEqual(self.locations(rows), ['lib/lib.kvist:7:45', 'main.kvist:4:25', 'main.kvist:4:34'])
        self.assertEqual(self.query('empty?', file=self.lib), [])
        self.assertEqual(self.locations(self.query('size-default', file=self.lib)), ['lib/lib.kvist:4:42'])
        self.assertEqual(self.query('amount', file=self.lib), [])
        self.assertEqual(self.locations(self.query('size', '--line', '3', '--column', '12')),
                         ['main.kvist:3:32'])

        method = '(size [amount: $Self] -> int)'
        group = f'(defprotocol Sized {method} (empty? [x: $Self] -> bool))'
        for name, kind, signature in [('size', 'method', method), ('api.size', 'method', method),
                                      ('api.Sized', 'protocol', group),
                                      ('api.Label', 'protocol', '(defprotocol Label (label [x: $Self] -> string))')]:
            with self.subTest(name=name):
                rows = self.query(name, command='lookup')
                self.assertIn((kind, name, signature), [(k, n, rest.split('\t')[3]) for k, n, rest in rows])

    def test_deftransform_declaration_is_not_a_usage(self):
        self.main.write_text('''(package main)
(deftransform positives (filter positive?))
(defn main [] (into []int positives values))
''')
        self.assertEqual(self.locations(self.query('positives')), ['main.kvist:3:27'])

    def test_namespaced_pattern_keys_bind_only_the_local_name(self):
        self.main.write_text("""(package main)
(def email 0)
(defn read [row: Data]
  (let [{:person/keys [email]} row] (println email))
  (println email))
""")
        self.assertEqual(self.locations(self.query('email')), ['main.kvist:5:12'])
        self.assertEqual(self.locations(self.query('email', '--line', '4', '--column', '24')),
                         ['main.kvist:4:46'])

    def test_map_destructuring_defaults_are_uses(self):
        self.main.write_text('''(package main)
(def fallback 10)
(defn main []
  (let [{:keys [value] :or {value fallback}} input] (println value)))
''')
        self.assertEqual(self.locations(self.query('fallback')), ['main.kvist:4:35'])
        self.assertEqual(self.locations(self.query('value', '--line', '4', '--column', '17')),
                         ['main.kvist:4:62'])

    def test_postfix_field_names_are_not_global_references(self):
        self.main.write_text('''(package main)
(def answer 1)
(defn main [] (println (user).answer answer))
''')
        self.assertEqual(self.locations(self.query('answer')), ['main.kvist:3:38'])

    def inspect(self, command, file, *args, status=0):
        p = subprocess.run([CLI, command, file, *args], cwd=self.root, text=True,
                           capture_output=True, timeout=30)
        self.assertEqual(p.returncode, status, p.stderr + p.stdout[:200])
        if status:
            return p.stderr
        return [row.split('\t') for row in p.stdout.splitlines()]

    def test_editor_queries_replace_the_logical_input_without_saving(self):
        path = self.write('widgets/main.kvist', '(package widgets)\n(defn stale [] -> int 1)\n')
        other = self.write('widgets/other.kvist', '(package widgets)\n(defn sibling [] -> int 2)\n')
        overlay = self.write('edits/buffer.tmp', path.read_text().replace('stale', 'fresh'))
        args = ('--source', overlay)
        for command in ('editor-symbols', 'complete'):
            rows = self.inspect(command, path, *args)
            local = [(row[1], row[-1]) for row in rows if row[0] == 'proc']
            self.assertEqual(local, [('fresh', str(path)), ('sibling', str(other))])
            self.assertEqual(len(self.inspect(command, path, 'stale', *args)), 1)
            self.assertEqual(self.inspect(command, path, 'stale')[1][-1], str(path))
            self.assertEqual(len(self.inspect(command, path, 'fresh')), 1)
        self.assertEqual(self.inspect('complete', path, 'fre', *args)[1][1], 'fresh')
        self.assertEqual(self.inspect('lookup', path, 'fresh', *args)[1][-1], str(path))
        self.assertIn([f'{path}:2'], self.inspect('doc', path, 'fresh', *args))
        self.assertEqual(self.inspect('xref', path, 'fresh', *args),
                         [[f'{path}:2:7', 'proc', 'fresh']])
        self.assertIn('stale', path.read_text())

    def test_editor_and_strict_inspection_share_anchor_and_overlay_selection(self):
        # A bare file name identifies the current directory. The edited
        # anchor can be new, and its overlay can be outside that directory.
        self.main.unlink()
        self.write('other.kvist', '(package main)\n(defn sibling [] -> int 2)\n')
        overlay = self.write('edits/buffer.tmp', '(package main)\n(defn fresh [] -> int 1)\n')
        args = ('main.kvist', '--source', overlay)

        def local_names():
            rows = self.inspect('editor-symbols', *args)
            return {r[1]: Path(r[-1]).name for r in rows if r[0] == 'proc'}

        expected = {'fresh': 'main.kvist', 'sibling': 'other.kvist'}
        # Broken siblings do not suppress completion. A strict inspector
        # must still diagnose the very same broken package.
        self.assertEqual(local_names(), expected)
        self.assertIn('broken.kvist', self.inspect('package-context', *args, status=1))
        (self.root / 'broken.kvist').unlink()
        rows = self.inspect('package-context', *args)
        self.assertEqual({Path(r[0]).name for r in rows[1:]}, set(expected.values()))
        self.assertEqual(local_names(), expected)
        self.assertFalse(self.main.exists())

    def test_editor_overlay_errors_keep_the_logical_path_and_byte_column(self):
        overlay = self.write('invalid.tmp', '(package main)\n(defn økt [] -> int (+ 1 2])\n')
        for command in ('editor-symbols', 'complete'):
            error = self.inspect(command, self.main, '--source', overlay, status=1)
            self.assertIn(f'{self.main}:2:28:', error)
            self.assertIn('økt', error)
            self.assertNotIn('invalid.tmp', error)
            self.inspect(command, self.main, '--source', status=2)
            self.inspect(command, self.main, '--source', overlay, '--source', overlay, status=2)

    def test_package_context_matches_directory_consumer(self):
        core = self.write('widgets/core.kvist', '(package widgets)\n(import arr "kvist:arr")\n')
        rows = self.write('widgets/rows.kvist', '''(package widgets)
(defstruct Row [deps: [dynamic]string])
(defn deps [] -> [dynamic]string (make [dynamic]string))
(defn rows [] -> [dynamic]Row
  (let [out (make [dynamic]Row)]
    (arr.push! out (Row :deps (deps)))
    out))
''')
        plain = self.inspect('package-context', rows)
        self.assertEqual(plain[0], 'file line column package selection kind detail'.split())
        self.assertEqual(plain[1][4:], ['single', 'file', 'input'])
        self.assertEqual(plain[3], [str(core), '2', '1', 'widgets', 'excluded', 'import',
                                    '(import arr "kvist:arr")'])
        self.assertIn('deps returns an owned result',
                      self.inspect('lifetimes', rows, '--locals', status=1))
        directory = self.inspect('package-context', rows, '--directory')
        self.assertTrue(all(r[4] == 'directory' for r in directory[1:]))
        trace = self.inspect('lifetimes', rows, '--locals', '--directory')
        self.assertTrue(all(len(r) == 9 for r in trace))
        self.assertTrue(any(r[0] == str(rows) and r[7] == 'invalidate' for r in trace))
        consumer = self.write('caller/main.kvist', '''(package main)
(import w "../widgets")
(defn main [] (let [rows (w.rows)] (println (len rows))))
''')
        self.inspect('frontend-check', consumer)
        anchor = self.write('widgets/widgets.kvist', '(package widgets)')
        anchored = self.inspect('package-context', rows)
        self.assertIn([str(anchor), '1', '1', 'widgets', 'anchored', 'file', 'anchor'], anchored)
        self.assertEqual(trace, self.inspect('lifetimes', rows, '--locals'))
        self.write('widgets/unrelated.kvist', '(package other)')
        self.assertEqual(anchored, self.inspect('package-context', rows))
        self.assertIn('must declare the same package',
                      self.inspect('lifetimes', rows, '--locals', '--directory', status=1))

    def test_call_inspection_uses_the_selected_unsaved_buffer(self):
        self.write('view/shared.kvist', '(package view) (defn compute [x: int] -> int (+ x 1))')
        target = 'view/consumer.kvist'
        text = '(package view)\n(defn demo [] -> int (compute 3))\n'
        buffer = self.write('buffer', text)
        rows = self.inspect('lifetimes', target, '--directory', '--source', buffer, '--calls')
        self.assertTrue(any(r[3:6] == ['compute', 'direct', 'compute'] and
                            r[6].endswith('shared.kvist') for r in rows), rows)
        self.assertFalse((self.root / target).exists())
        self.write(target, text)
        self.assertEqual(rows, self.inspect('lifetimes', target, '--calls', '--directory'))
        self.write(target, '(package stale) (')
        self.assertEqual(rows, self.inspect('lifetimes', target, '--calls', '--source', buffer, '--directory'))
        buffer.write_text('(package other)')
        self.assertIn('must declare the same package',
                      self.inspect('lifetimes', target, '--source', buffer, '--calls', '--directory', status=1))
        self.inspect('lifetimes', target, '--calls', '--calls', status=2)
        self.inspect('lifetimes', target, '--directory', status=2)
        self.inspect('requirements', target, '--calls', status=2)

    def test_local_options_do_not_depend_on_position(self):
        file = self.write('records/screen.kvist', '(package records)')
        buffer = self.write('buffer', '(package records) (defn run [] (let [a (make [dynamic]int)] (delete a)))')
        rows = self.inspect('lifetimes', file, '--locals', '--directory', '--source', buffer)
        self.assertGreater(len(rows), 1)
        self.assertEqual(rows, self.inspect('lifetimes', file, '--directory', '--locals', '--source', buffer))
        self.assertEqual(rows, self.inspect('lifetimes', file, '--source', buffer, '--directory', '--locals'))
        for args in [('--locals', '--locals'), ('--directory',), ('--calls', '--locals'),
                     ('--source', '--locals'), ('--locals', '--directory', '--directory')]:
            self.inspect('lifetimes', file, *args, status=2)
        self.inspect('package-context', file, '--locals', status=2)

    def test_local_element_storage_uses_the_selected_cleanup_body(self):
        lib = self.write('records/cleanup.kvist', '''(package records)
(defn finish [rows: [dynamic]Row]
  (for [r rows] (delete r.items))
  (delete rows))
''')
        file = self.write('records/screen.kvist', '(package records)')
        buffer = self.write('buffer', '''(package records)
(defstruct Cell [value: [dynamic]int])
(defstruct Row [items: [dynamic]Cell])
(defn pending []
  (let [current (make [dynamic]Row 1)]
    (finish current)))
''')

        def details():
            report = self.inspect('lifetimes', file, '--locals', '--directory', '--source', buffer)
            self.assertTrue(all(len(row) == 9 and row[0] == str(file) for row in report[1:]))
            return [row[8] for row in report[1:] if row[7] == 'element-storage']

        self.assertCountEqual(details(), [
            'finish deletes current[].items before current',
            'delete of current[].items does not release current[].items[].value',
        ])
        lib.write_text('(package records) (defn finish [rows: [dynamic]Row] (delete rows))')
        self.assertEqual(details(), ['delete of current does not release current[].items'])
        self.assertEqual(file.read_text(), '(package records)')

    def test_local_loop_origins_use_selected_consumer_and_overlay(self):
        self.write('screen/consumer.kvist', '(package screen) (defn accept [x: [dynamic]int] (delete x))')
        file = self.write('screen/items.kvist', '(package screen)')
        buffer = self.write('buffer', '''(package screen)
(defn pending [steps: []int]
  (let [current (make [dynamic]int 1)]
    (for [step steps]
      (let [next (make [dynamic]int step)]
        (delete current)
        (set! current next)))
    (accept current)))
''')
        single = self.inspect('lifetimes', file, '--locals', '--source', buffer)
        self.assertTrue(any(r[8] == 'KVO002 unreleased local' for r in single))
        package = self.inspect('lifetimes', file, '--locals', '--directory', '--source', buffer)
        self.assertTrue(all(len(r) == 9 and r[0] == str(file) for r in package[1:]))
        self.assertFalse(any('KVO002' in r[8] for r in package))
        self.assertIn([str(file), '8', '13', 'pending', 'current', '3', '9', 'transfer',
                       'Transfer to accept at 8:6 (from 3:17 or 5:18 via 7:23)'], package)
        self.assertEqual(file.read_text(), '(package screen)')

    def test_directory_inspection_preserves_overlay_and_relative_locations(self):
        self.write('modules/defs.kvist', '(package modules)\n(defn fetch [xs: $S] -> int (let [[_ ok] (first xs)] (if ok 2 1)))')
        overlay = self.write('changed.tmp', '''(package modules)
(import
  arr "kvist:arr")
(defn view [xs: $X] -> int (fetch xs))
''')
        new = 'modules/new.kvist'
        context = self.inspect('package-context', new, '--source', overlay, '--directory')
        self.assertEqual(context[-1], [new, '2', '1', 'modules', 'directory', 'import',
                                       '(import arr "kvist:arr")'])
        self.assertEqual(sum(r[0] == new and r[5] == 'file' for r in context), 1)
        self.assertFalse((self.root / new).exists())
        self.write(new, '(package stale) (')
        self.assertEqual(context, self.inspect('package-context', new, '--directory', '--source', overlay))
        self.assertEqual((self.root / new).read_text(), '(package stale) (')
        report = self.inspect('requirements', new, '--directory', '--source', overlay)
        self.assertTrue(any(r[0] == new and r[3] == 'view' and r[7] == 'modules/defs.kvist'
                            for r in report), report)
        overlay.write_text('(package other)')
        self.assertIn('must declare the same package',
                      self.inspect('requirements', new, '--source', overlay, '--directory', status=1))
        self.inspect('lifetimes', new, '--calls', '--locals', status=2)
        self.inspect('package-context', new, '--directory', '--directory', status=2)


if __name__ == '__main__':
    unittest.main()
