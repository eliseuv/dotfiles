import runpy
import unittest
from pathlib import Path

lint = runpy.run_path(str(Path(__file__).with_name('aven-lint.py')))['lint']


def fixture():
    tasks, contexts = [], {}
    for epic in ('a', 'b'):
        for suffix, kind, meta, description in (
            ('', 'project', {'track': 'project', 'repo': '/tmp/' + epic}, '## Goals\nG\n## Non-goals\nN'),
            ('p', 'poc', {'poc': 'P1'}, '## Objective\nO\n## Scope\nS\n## Acceptance\nA\n## Verification\nV'),
            ('c', 'checkpoint', {'cp': 'CP-1', 'poc': 'P1'}, '## Deliverables\nD\n## Acceptance\nA\n## Verification\nV'),
        ):
            tid = epic + suffix
            # The epics are started: only a started epic may hold extracted work.
            task = dict(id=tid, ref=tid, project='group', status='todo' if suffix else 'active', is_epic=not suffix)
            parent = {'id': epic} if suffix else None
            task['epic_parent'] = parent
            tasks.append(task)
            notes = [] if suffix else [{'body': 'Handoff: P1 CP-1, next: run it.'}]
            contexts[tid] = dict(task={**task, 'description': description}, metadata={'kind': kind, **meta}, epic_parent=parent, notes=notes, dependencies={'depends_on': [], 'blocks': []})
        contexts[epic + 'p']['dependencies']['depends_on'] = [{'id': epic + 'c', 'display_ref': epic + 'c', 'status': 'todo', 'deleted': False}]
    return tasks, contexts


class EpicRepos(unittest.TestCase):
    def test_two_epics_can_each_have_p1(self):
        self.assertEqual(lint(*fixture()), ([], []))

    def test_checkpoint_cannot_use_other_epics_poc(self):
        tasks, contexts = fixture()
        contexts['ap']['metadata']['poc'] = 'P2'
        errors, _ = lint(tasks, contexts)
        self.assertTrue(any('ac: checkpoint names poc=P1' in e for e in errors), errors)

    def test_missing_and_relative_repo_fail(self):
        for repo in ('', 'relative/path'):
            tasks, contexts = fixture()
            contexts['a']['metadata']['repo'] = repo
            self.assertTrue(any('a: epic' in e for e in lint(tasks, contexts)[0]))

    def test_plain_epic_needs_repo_too(self):
        tasks, contexts = fixture()
        contexts['a']['metadata'] = {'repo': '/tmp/a'}
        # Remove structured children: this is an organizational epic.
        tasks = [t for t in tasks if t['id'] == 'a']
        self.assertEqual(lint(tasks, contexts), ([], []))
        contexts['a']['metadata'].clear()
        self.assertTrue(lint(tasks, contexts)[0])

    def test_canceled_epic_does_not_need_repo(self):
        tasks, contexts = fixture()
        tasks = [dict(t, status='canceled') for t in tasks if t['id'] == 'a']
        contexts['a']['metadata'].pop('repo')
        self.assertEqual(lint(tasks, contexts), ([], []))

    def test_empty_project_needs_no_repo(self):
        self.assertEqual(lint([], {}), ([], []))



def manual_fixture(description, status='todo'):
    tasks, contexts = fixture()
    task = dict(id='m', ref='m', project='group', status=status, is_epic=False, epic_parent=None)
    tasks.append(task)
    contexts['m'] = dict(task={**task, 'description': description}, metadata={'kind': 'manual'}, epic_parent=None, notes=[], dependencies={'depends_on': [], 'blocks': []})
    return tasks, contexts


class ManualTasks(unittest.TestCase):
    FULL = '## Context\nC\n## Hazards\nNone.\n## Steps\n1. S\n## Afterwards\nA'

    def test_complete_manual_task_passes(self):
        self.assertEqual(lint(*manual_fixture(self.FULL)), ([], []))

    def test_planned_manual_task_needs_every_section(self):
        errors, _ = lint(*manual_fixture('## Context\nC\n## Steps\n1. S'))
        self.assertEqual(sorted(errors), ["m: manual task has no '## Afterwards' section", "m: manual task has no '## Hazards' section"])

    def test_draft_manual_task_needs_no_sections(self):
        self.assertEqual(lint(*manual_fixture('', status='backlog')), ([], []))

    def test_checkpoint_may_depend_on_manual_task(self):
        tasks, contexts = manual_fixture(self.FULL)
        contexts['ac']['dependencies']['depends_on'] = [{'id': 'm', 'display_ref': 'm', 'status': 'todo', 'deleted': False}]
        self.assertEqual(lint(tasks, contexts), ([], []))


def learning_epic(description, status='todo'):
    """One learning epic with no extracted units; the plan is in `description`."""
    task = dict(id='l', ref='l', project='group', status=status, is_epic=True, epic_parent=None)
    notes = [{'body': 'Handoff: U1, next: start.'}] if status == 'active' else []
    context = dict(task={**task, 'description': '## Goals\nG\n## Non-goals\nN\n' + description},
                   metadata={'kind': 'project', 'track': 'learning', 'repo': '/tmp/l'},
                   epic_parent=None, notes=notes, dependencies={'depends_on': [], 'blocks': []})
    return [task], {'l': context}


UNIT = '#### Build\nB\n#### Milestone\nM\n#### Checkpoint\nC\n'


class Plans(unittest.TestCase):
    def test_plan_only_epic_passes(self):
        plan = '## Plan\nIntro prose.\n### A/U1 First\n' + UNIT + '### A/U2 Second\nDepends on: A/U1\n' + UNIT
        self.assertEqual(lint(*learning_epic(plan)), ([], []))

    def test_plan_item_needs_its_sections(self):
        errors, _ = lint(*learning_epic('## Plan\n### U1 First\n#### Build\nB\n'))
        self.assertEqual(sorted(errors), ["l: plan item U1 has no '#### Checkpoint' section",
                                          "l: plan item U1 has no '#### Milestone' section"])

    def test_unresolved_dependency_fails(self):
        errors, _ = lint(*learning_epic('## Plan\n### U1 First\nDepends on: U9\n' + UNIT))
        self.assertEqual(errors, ["l: plan item U1 depends on 'U9', which resolves to nothing"])

    def test_task_refs_and_other_epics_resolve(self):
        plan = '## Plan\n### U1 First\nDepends on: CAR-DD9A, OTHER-EPIC U3\n' + UNIT
        self.assertEqual(lint(*learning_epic(plan)), ([], []))

    def test_stray_heading_and_track_mismatch_fail(self):
        errors, _ = lint(*learning_epic('## Plan\n### Notes\n### P1 A POC\n#### Objective\nO\n#### Scope\nS\n'))
        self.assertIn("l: '### Notes' in '## Plan' is not a plan item (U<n>, <topic>/U<n>, P<n> or CP-<n>)", errors)
        self.assertIn("l: plan item P1 does not fit a track=learning epic", errors)

    def test_checkpoint_needs_a_known_poc(self):
        tasks, contexts = fixture()
        contexts['a']['task']['description'] += '\n## Plan\n### CP-2 Next\nPOC: P7\n#### Deliverables\nD\n'
        errors, _ = lint(tasks, contexts)
        self.assertEqual(errors, ["a: plan item CP-2 names POC P7, which is neither planned nor a task"])

    def test_extracted_item_left_in_plan_fails(self):
        tasks, contexts = fixture()
        contexts['a']['task']['description'] += '\n## Plan\n### CP-1 Again\nPOC: P1\n#### Deliverables\nD\n'
        errors, _ = lint(tasks, contexts)
        self.assertEqual(errors, ["a: plan item CP-1 is already a task; remove it from '## Plan'"])

    def test_unstarted_epic_with_extracted_work_fails(self):
        tasks, contexts = fixture()
        tasks[0]['status'] = 'todo'
        contexts['a']['task']['status'] = 'todo'
        errors, _ = lint(tasks, contexts)
        self.assertEqual(errors, ["a: epic has not started but holds open ap, ac; fold them back into '## Plan' or start the epic"])

    def test_active_epic_with_only_plan_left_warns(self):
        _, warnings = lint(*learning_epic('## Plan\n### U1 First\n' + UNIT, status='active'))
        self.assertEqual(warnings, ["l: active epic has no open POC, checkpoint or unit; extract the next ready plan item"])


unittest.main()
