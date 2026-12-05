import runpy
import unittest
from pathlib import Path

extract = runpy.run_path(str(Path(__file__).with_name('aven-extract.py')))

PLAN = '''## Goals
G

## Plan

Prose.

### P1 First
#### Objective
O
#### Scope
S
#### Acceptance
A
#### Verification
V

### CP-1 Slice
POC: P1
Depends on: CP-2
#### Deliverables
D
```
#### kept
```

### CP-2 Base
POC: P1
#### Deliverables
D

### P2 Second
Depends on: P1, CP-1
#### Objective
O
#### Scope
S

### CP-3 Later
POC: P2
#### Deliverables
D

## Notes
After the plan.
'''


def epic(description=PLAN):
    task = dict(id='e', ref='E-1', project='p', status='active', is_epic=True, epic_parent=None)
    context = dict(task={**task, 'description': description, 'display_ref': 'E-1'},
                   metadata={'kind': 'project', 'track': 'project'}, epic_parent=None)
    return task, context


def child(tid, kind, status, **metadata):
    task = dict(id=tid, ref='E-' + tid, project='p', status=status, is_epic=False)
    return task, dict(task=task, metadata={'kind': kind, **metadata}, epic_parent={'id': 'e'})


class Grouping(unittest.TestCase):
    def labels(self, groups):
        return [[m['label'] for m in members] for members, _ in groups]

    def test_poc_goes_with_its_checkpoints_and_inner_dependencies_do_not_block(self):
        task, context = epic()
        groups, held = extract['plan'](context, [task], {'e': context})
        self.assertEqual(self.labels(groups), [['P1', 'CP-1', 'CP-2']])
        self.assertEqual(held, [('P2', 'P1 is not done (planned); CP-1 is not done (planned)')])

    def test_next_poc_waits_for_extracted_work_to_be_done(self):
        description = PLAN.split('### P1')[0] + '### P2' + PLAN.split('### P2')[1]
        description = description.replace('Depends on: P1, CP-1', 'Depends on: P1')
        task, context = epic(description)
        for status, expected in (('todo', []), ('done', [['P2', 'CP-3']])):
            poc, poc_context = child('p1', 'poc', status, poc='P1')
            groups, _ = extract['plan'](context, [task, poc], {'e': context, 'p1': poc_context})
            self.assertEqual(self.labels(groups), expected)

    def test_late_checkpoint_joins_its_open_poc(self):
        task, context = epic('## Plan\n### CP-9 Late\nPOC: P1\n#### Deliverables\nD\n')
        poc, poc_context = child('p1', 'poc', 'active', poc='P1')
        groups, held = extract['plan'](context, [task, poc], {'e': context, 'p1': poc_context})
        self.assertEqual(self.labels(groups), [['CP-9']])
        self.assertEqual(groups[0][1]['ref'], 'E-p1')

    def test_poc_without_checkpoints_is_held(self):
        task, context = epic('## Plan\n### P1 Alone\n#### Objective\nO\n#### Scope\nS\n')
        groups, held = extract['plan'](context, [task], {'e': context})
        self.assertEqual((groups, held), ([], [('P1', 'the POC has no checkpoints in the plan')]))


class Text(unittest.TestCase):
    def test_item_description_raises_sections_outside_code(self):
        start, end = next((s, e) for label, s, e in extract['plan_spans'](PLAN) if label == 'CP-1')
        self.assertEqual(extract['item_description'](PLAN[start:end]),
                         '## Deliverables\nD\n```\n#### kept\n```\n')

    def test_rewrite_removes_items_and_points_labels_at_refs(self):
        rewritten = extract['rewrite_plan'](PLAN, {'P1': 'E-A', 'CP-1': 'E-B', 'CP-2': 'E-C'})
        self.assertNotIn('### P1', rewritten)
        self.assertNotIn('### CP-2', rewritten)
        self.assertIn('Prose.', rewritten)
        self.assertIn('Depends on: E-A, E-B', rewritten)
        self.assertTrue(rewritten.endswith('## Notes\nAfter the plan.\n'))

    def test_unit_metadata_carries_its_strand(self):
        self.assertEqual(extract['item_metadata']('A/U2', 'unit', None), {'kind': 'unit', 'unit': 'U2', 'topic': 'A'})
        self.assertEqual(extract['item_metadata']('U2', 'unit', None), {'kind': 'unit', 'unit': 'U2'})


if __name__ == '__main__':
    unittest.main()
