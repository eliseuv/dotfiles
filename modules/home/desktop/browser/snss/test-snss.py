import os
import runpy
import struct
import tempfile
import unittest
from pathlib import Path

snss = runpy.run_path(str(Path(__file__).with_name('snss.py')))
Command = snss['Command']
pair = snss['pair']


def nav(tab_id, index, url, title='t'):
    return Command(6, snss['encode_navigation'](tab_id, index, url, title))


def session(*extra):
    """One window (id 10) with tabs 11, 12, 13; tab 13 repeats tab 11's URL."""
    commands = [pair(9, 10, 0), Command(14, struct.pack('<6i', 10, 0, 0, 800, 600, 3)), Command(20, struct.pack('<i', 10))]
    for tab_id, url in ((11, 'https://a.example/'), (12, 'https://b.example/'), (13, 'https://a.example/')):
        commands += [pair(0, 10, tab_id), pair(2, tab_id, tab_id - 11), nav(tab_id, 0, 'https://old.example/'),
                     nav(tab_id, 1, url, 'page ' + url), pair(7, tab_id, 1), pair(12, tab_id, 0)]
    commands.append(Command(255, b''))
    return commands + list(extra)


def replay(commands):
    return snss['build_session'](commands)


def urls(model):
    return [[t['current']['url'] for t in w['tabs']] for w in model['windows']]


class Framing(unittest.TestCase):
    def test_roundtrip_is_byte_identical_including_unknown_ids(self):
        data = snss['write_snss'](3, session(Command(200, b'\x01\x02\x03')))
        version, commands, trailing = snss['read_snss'](data)
        self.assertEqual((version, trailing), (3, 0))
        self.assertEqual(snss['write_snss'](version, commands), data)
        self.assertEqual(commands[-1].id, 200)

    def test_size_counts_the_id_byte(self):
        data = b'SNSS' + struct.pack('<i', 3) + struct.pack('<H', 5) + bytes([7]) + b'abcd'
        _, commands, _ = snss['read_snss'](data)
        self.assertEqual((commands[0].id, commands[0].payload), (7, b'abcd'))

    def test_truncated_tail_is_reported_not_fatal(self):
        data = snss['write_snss'](3, session()) + struct.pack('<H', 50) + b'\x06abc'
        _, commands, trailing = snss['read_snss'](data)
        self.assertEqual(len(commands), len(session()))
        self.assertEqual(trailing, 6)

    def test_rejects_bad_magic_and_encrypted(self):
        with self.assertRaises(snss['SnssError']):
            snss['read_snss'](b'NOPE' + bytes(8))
        with self.assertRaises(snss['SnssError']):
            snss['read_snss'](b'SNSS' + struct.pack('<i', 2))

    def test_oversized_payload_is_refused(self):
        with self.assertRaises(snss['SnssError']):
            snss['write_snss'](3, [Command(6, bytes(70000))])


class Decoding(unittest.TestCase):
    def test_navigation_fields_and_padding(self):
        for title in ('', 'a', 'ab', 'abc', 'héllo ✓'):
            payload = snss['encode_navigation'](5, 2, 'https://x.example/ab', title)
            decoded = snss['decode_navigation'](payload)
            self.assertEqual((decoded['tab_id'], decoded['index'], decoded['title']), (5, 2, title))
            self.assertEqual(decoded['url'], 'https://x.example/ab')
            self.assertEqual(decoded['original_request_url'], 'https://x.example/ab')
            self.assertEqual(len(payload) % 4, 0)

    def test_old_navigation_without_trailing_fields(self):
        full = snss['encode_navigation'](5, 0, 'https://x.example/', 'T')
        # Keep only the fields up to transition/type_mask, as an old file would.
        reader = snss['Reader'](full, 4)
        reader.i32(), reader.i32(), reader.string(), reader.string16(), reader.string(), reader.i32(), reader.i32()
        short = snss['pickle'](full[4:reader.pos])
        decoded = snss['decode_navigation'](short)
        self.assertEqual(decoded['url'], 'https://x.example/')
        self.assertNotIn('referrer_url', decoded)

    def test_garbage_navigation_is_unknown_not_a_crash(self):
        self.assertEqual(snss['decode_command'](Command(6, b'\x01\x02'))[0], 'unknown')

    def test_timestamp_epoch_is_1601(self):
        self.assertEqual(snss['webkit_to_iso'](11644473600 * 10**6), '1970-01-01T00:00:00+00:00')
        self.assertIsNone(snss['webkit_to_iso'](0))


class Model(unittest.TestCase):
    def test_replay_builds_windows_and_tabs(self):
        model = replay(session())
        self.assertEqual(urls(model), [['https://a.example/', 'https://b.example/', 'https://a.example/']])
        window = model['windows'][0]
        self.assertTrue(window['active'])
        self.assertEqual(window['bounds']['show_state'], 'maximized')
        self.assertEqual(len(window['tabs'][0]['navigations']), 2)

    def test_closed_tab_and_window_disappear(self):
        model = replay(session(snss['closed'](16, 12)))
        self.assertEqual(urls(model), [['https://a.example/', 'https://a.example/']])
        self.assertEqual(replay(session(snss['closed'](17, 10)))['windows'], [])

    def test_prune_back_and_front(self):
        model = replay(session(pair(5, 11, 1)))
        self.assertEqual(len(model['windows'][0]['tabs'][0]['navigations']), 1)
        model = replay(session(pair(11, 11, 1)))
        tab = model['windows'][0]['tabs'][0]
        self.assertEqual((len(tab['navigations']), tab['current']['url']), (1, 'https://a.example/'))

    def test_extra_data_and_unknown_counted(self):
        extra = Command(34, snss['pickle'](struct.pack('<i', 10) + snss['pack_string']('k') + snss['pack_string']('v')))
        model = replay(session(extra, Command(201, b'x')))
        self.assertEqual(model['windows'][0]['extra'], {'k': 'v'})
        self.assertEqual(model['unknown_commands'], {201: 1})


class Edits(unittest.TestCase):
    def after(self, edit):
        commands = session()
        model = replay(commands)
        return replay(commands + edit(model, commands))

    def test_close_tab(self):
        model = self.after(lambda m, c: snss['edit_close_tabs'](m, [12]))
        self.assertEqual(urls(model), [['https://a.example/', 'https://a.example/']])

    def test_unknown_tab_is_an_error(self):
        with self.assertRaises(snss['SnssError']):
            snss['edit_close_tabs'](replay(session()), [999])

    def test_pin(self):
        model = self.after(lambda m, c: snss['edit_pin'](m, 12, True))
        self.assertEqual([t['pinned'] for t in model['windows'][0]['tabs']], [False, True, False])

    def test_dedupe_keeps_the_first(self):
        model = self.after(lambda m, c: snss['edit_dedupe'](m))
        self.assertEqual([t['id'] for t in model['windows'][0]['tabs']], [11, 12])

    def test_move_within_window(self):
        model = self.after(lambda m, c: snss['edit_move_tabs'](m, [13], 10, 0))
        self.assertEqual([t['id'] for t in model['windows'][0]['tabs']], [13, 11, 12])

    def test_move_between_windows(self):
        second = [pair(9, 20, 0), pair(0, 20, 21), pair(2, 21, 0), nav(21, 0, 'https://c.example/'), pair(7, 21, 0)]
        commands = session() + second
        model = replay(commands)
        model = replay(commands + snss['edit_move_tabs'](model, [11], 20))
        by_window = {w['id']: [t['id'] for t in w['tabs']] for w in model['windows']}
        self.assertEqual(by_window, {10: [12, 13], 20: [21, 11]})

    def multi(self):
        """Window 10 holds tabs 11 (a.example, pinned), 12 (b.example), 13 (a.example); window 20 holds 21."""
        second = [pair(9, 20, 0), pair(0, 20, 21), pair(2, 21, 0), nav(21, 0, 'https://c.example/'), pair(7, 21, 0)]
        return session(pair(12, 11, 1), *second)

    def order(self, model, window_id=10):
        return [t['id'] for w in model['windows'] if w['id'] == window_id for t in w['tabs']]

    def test_reorder_applies_the_whole_order_and_only_touches_changes(self):
        commands = session()
        model = replay(commands)
        records = snss['edit_reorder'](model, 10, [11, 13, 12])
        self.assertEqual(len(records), 2)  # tab 11 is already first
        self.assertEqual(self.order(replay(commands + records)), [11, 13, 12])
        self.assertEqual(snss['edit_reorder'](model, 10, [11, 12, 13]), [])

    def test_reorder_rejects_missing_repeated_unknown_and_unpinned_first(self):
        model = replay(session(pair(12, 12, 1)))
        for bad in ([11, 12], [11, 12, 12], [11, 12, 99], [11, 12, 13]):
            with self.assertRaises(snss['SnssError'], msg=bad):
                snss['edit_reorder'](model, 10, bad)

    def test_sort_by_domain_title_and_reverse_keep_pinned_first(self):
        commands = self.multi()
        model = replay(commands)
        for by, reverse, expected in (('domain', False, [11, 13, 12]), ('domain', True, [11, 12, 13]),
                                      ('url', False, [11, 13, 12]), ('title', True, [11, 12, 13])):
            records = snss['edit_sort'](model, 10, by, reverse)
            self.assertEqual(self.order(replay(commands + records)), expected, (by, reverse))

    def test_sort_is_stable_and_idempotent(self):
        commands = self.multi()
        once = commands + snss['edit_sort'](replay(commands), 10, 'domain')
        self.assertEqual(snss['edit_sort'](replay(once), 10, 'domain'), [])

    def test_sort_leaves_other_windows_alone(self):
        commands = self.multi()
        records = snss['edit_sort'](replay(commands), 10, 'domain', True)
        self.assertEqual(self.order(replay(commands + records), 20), [21])

    def test_group_by_domain_keeps_first_appearance_order(self):
        commands = session(pair(12, 11, 0), nav(12, 2, 'https://b.example/x'))
        mixed = [pair(2, 11, 2), pair(2, 12, 0), pair(2, 13, 1)]  # order 12, 13, 11 -> b, a, a
        commands += mixed
        records = snss['edit_sort'](replay(commands), 10, group_by_domain=True)
        self.assertEqual(self.order(replay(commands + records)), [12, 13, 11])

    def test_sort_by_last_active_orders_by_time(self):
        stamps = [Command(21, struct.pack('<iiq', t, 0, when)) for t, when in ((11, 300), (12, 100), (13, 200))]
        commands = session(*stamps)
        records = snss['edit_sort'](replay(commands), 10, 'last-active')
        self.assertEqual(self.order(replay(commands + records)), [12, 13, 11])

    def test_move_several_tabs_in_the_given_order_and_close_up_the_source(self):
        commands = self.multi()
        model = replay(commands)
        model = replay(commands + snss['edit_move_tabs'](model, [13, 12], 20, 0))
        self.assertEqual(self.order(model, 20), [13, 12, 21])
        self.assertEqual(self.order(model, 10), [11])

    def test_prune_history_keeps_current_page(self):
        model = self.after(lambda m, c: snss['edit_prune_history'](m))
        self.assertTrue(all(len(t['navigations']) == 1 for t in model['windows'][0]['tabs']))

    def test_add_tab_gets_a_fresh_id_and_becomes_current(self):
        commands = session()
        model = replay(commands)
        model = replay(commands + snss['edit_add_tab'](model, commands, 'https://new.example/', title='New', pinned=True))
        tab = model['windows'][0]['tabs'][0]  # pinned: first
        self.assertEqual((tab['id'], tab['pinned'], tab['current']['url'], tab['current']['title']),
                         (14, True, 'https://new.example/', 'New'))

    def test_add_pinned_tab_goes_before_unpinned_ones(self):
        commands = session(pair(12, 11, 1))
        model = replay(commands)
        model = replay(commands + snss['edit_add_tab'](model, commands, 'https://new.example/', pinned=True))
        self.assertEqual([t['id'] for t in model['windows'][0]['tabs']], [11, 14, 12, 13])

    def test_edited_file_still_parses_and_keeps_original_records(self):
        commands = session(Command(200, b'keep'))
        data = snss['write_snss'](3, commands + snss['edit_close_tabs'](replay(commands), [11]))
        _, back, _ = snss['read_snss'](data)
        self.assertEqual([c.id for c in back[:len(commands)]], [c.id for c in commands])


class Cli(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / 'Session_1'
        self.path.write_bytes(snss['write_snss'](3, session()))
        self.original = self.path.read_bytes()

    def run_cli(self, *argv):
        with tempfile.TemporaryFile('w+') as out:
            import contextlib
            import json
            with contextlib.redirect_stdout(out):
                code = snss['main'](list(argv))
            out.seek(0)
            text = out.read()
        return code, json.loads(text) if text.strip().startswith(('{', '[')) else text

    def test_dry_run_writes_nothing(self):
        before = set(os.listdir(self.directory.name))
        code, result = self.run_cli('close-tab', '11', '-n', '-f', str(self.path))
        self.assertEqual(code, 0)
        self.assertTrue(result['dry_run'])
        self.assertEqual(set(os.listdir(self.directory.name)), before)

    def test_default_output_leaves_the_source_untouched(self):
        out = Path(self.directory.name) / 'out'
        code, result = self.run_cli('close-tab', '11', '--out', str(out), '-f', str(self.path))
        self.assertEqual(code, 0)
        self.assertEqual(self.path.read_bytes(), self.original)
        _, commands, _ = snss['read_snss'](out.read_bytes())
        self.assertEqual(len(replay(commands)['windows'][0]['tabs']), 2)

    def test_in_place_refuses_while_the_browser_runs(self):
        running = snss['apply_edit'].__globals__
        original = running['browser_running']
        running['browser_running'] = lambda: True
        try:
            code, _ = self.run_cli('close-tab', '11', '--in-place', '-f', str(self.path))
        finally:
            running['browser_running'] = original
        self.assertEqual(code, 1)
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_in_place_backs_up_and_edits(self):
        state = Path(self.directory.name) / 'state'
        os.environ['XDG_STATE_HOME'] = str(state)
        running = snss['apply_edit'].__globals__
        original = running['browser_running']
        running['browser_running'] = lambda: False
        try:
            code, result = self.run_cli('close-tab', '11', '--in-place', '-f', str(self.path))
        finally:
            running['browser_running'] = original
            del os.environ['XDG_STATE_HOME']
        self.assertEqual(code, 0)
        self.assertEqual(Path(result['backup']).read_bytes(), self.original)
        _, commands, _ = snss['read_snss'](self.path.read_bytes())
        self.assertEqual(len(replay(commands)['windows'][0]['tabs']), 2)

    def test_sort_cli_needs_a_window_when_there_are_several(self):
        path = Path(self.directory.name) / 'Session_2'
        path.write_bytes(snss['write_snss'](3, session(pair(9, 20, 0), pair(0, 20, 21), pair(2, 21, 0), nav(21, 0, 'https://c.example/'))))
        code, _ = self.run_cli('sort', '-n', '-f', str(path))
        self.assertEqual(code, 1)
        code, result = self.run_cli('sort', '--by', 'url', '--all-windows', '-n', '-f', str(path))
        self.assertEqual(code, 0)

    def test_move_tab_match_and_reorder_stdin(self):
        code, result = self.run_cli('move-tab', '--match', 'b.example', '--window', '10', '--index', '0', '-n', '-f', str(self.path))
        self.assertEqual(code, 0)
        self.assertEqual([r['fields']['tab_id'] for r in result['would_append']], [12, 11, 13][:len(result['would_append'])])
        code, _ = self.run_cli('reorder', '--window', '10', '11', '12', '-n', '-f', str(self.path))
        self.assertEqual(code, 1)

    def test_tabs_files_are_read_only(self):
        tabs = Path(self.directory.name) / 'Tabs_1'
        tabs.write_bytes(self.original)
        code, _ = self.run_cli('close-tab', '11', '-f', str(tabs))
        self.assertEqual(code, 1)


if __name__ == '__main__':
    unittest.main()
