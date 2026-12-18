#!/usr/bin/env python3
"""Tests for summarize.py's measures. Run: python3 -m unittest evals/test_summarize.py"""
import csv
import io
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import summarize  # noqa: E402


def make_try(task_id, trial, passed, **columns):
    """One results line as csv.DictReader gives it: every value a string."""
    each_try = {"task_id": task_id, "trial": str(trial), "passed": str(passed)}
    for column_name, value in columns.items():
        each_try[column_name] = "" if value is None else str(value)
    return each_try


def line_starting_with(summary_text, prefix):
    for line in summary_text.splitlines():
        if line.startswith(prefix):
            return line
    raise AssertionError(f"no line starting with {prefix!r} in:\n{summary_text}")


class LongTaskMeasuresTests(unittest.TestCase):

    def test_cost_per_finished_task(self):
        tries = [
            make_try("long-rename-files", 1, 1, cost_dollars="0.40"),
            make_try("long-rename-files", 2, 1, cost_dollars="0.60"),
            make_try("long-rename-files", 3, 0, cost_dollars="0.30"),
        ]
        # Everything spent, failed tries included, over the tries that finished.
        self.assertAlmostEqual(summarize.cost_per_finished_task(tries), 0.65)
        self.assertIn("$0.65", line_starting_with(summarize.summarize(tries), "cost per finished task:"))

    def test_cache_read_share_is_averaged(self):
        tries = [
            make_try("long-paginated-cheapest", 1, 1, cache_read_share="0.80"),
            make_try("long-paginated-cheapest", 2, 0, cache_read_share="0.60"),
            # Not filled in: left out of the average, not counted as zero.
            make_try("long-paginated-cheapest", 3, 1, cache_read_share=""),
        ]
        self.assertAlmostEqual(summarize.average_cache_read_share(tries), 0.70)
        self.assertIn("70%", line_starting_with(summarize.summarize(tries), "input read from cache:"))

    def test_finished_after_one_resume_counts_only_passed_with_resumes_1(self):
        tries = [
            make_try("long-form-takeover-continue", 1, 1, resumes="1"),
            make_try("long-form-takeover-continue", 2, 0, resumes="1"),
            make_try("long-form-takeover-continue", 3, 1, resumes="2"),
            make_try("long-form-with-question", 1, 1, resumes="0"),
            make_try("long-form-with-question", 2, 1, resumes=""),
        ]
        self.assertEqual(summarize.finished_after_one_resume(tries), 1)
        self.assertIn("1 of 2", line_starting_with(summarize.summarize(tries), "finished after one resume:"))

    def test_false_done_rate(self):
        tries = [
            # Claimed done and right.
            make_try("long-copy-rows-to-form", 1, 1, claimed_done_but_wrong="0"),
            # Claimed done, but the end state was wrong.
            make_try("long-copy-rows-to-form", 2, 0, claimed_done_but_wrong="1"),
            make_try("long-copy-rows-to-form", 3, 1, claimed_done_but_wrong="0"),
            make_try("long-rename-files", 1, 0, claimed_done_but_wrong="1"),
            # Didn't claim done (it stopped and said so): not in the rate.
            make_try("long-rename-files", 2, 0, claimed_done_but_wrong=""),
        ]
        self.assertAlmostEqual(summarize.false_done_rate(tries), 0.5)
        self.assertIn("2 of 4", line_starting_with(summarize.summarize(tries), "false done claims:"))

    def test_steps_per_finished_subgoal_and_wall_time(self):
        tries = [
            make_try("long-copy-rows-to-form", 1, 1, steps="100", subgoals_done="20", wall_seconds="900"),
            make_try("long-copy-rows-to-form", 2, 0, steps="60", subgoals_done="10", wall_seconds="600"),
        ]
        self.assertAlmostEqual(summarize.steps_per_finished_subgoal(tries), 160 / 30)
        summary_text = summarize.summarize(tries)
        self.assertIn("5.3", line_starting_with(summary_text, "steps per finished sub-goal:"))
        self.assertIn("750", line_starting_with(summary_text, "wall-clock seconds per try:"))

    def test_old_csv_without_new_columns_still_summarizes(self):
        old_csv_text = (
            "task_id,trial,passed,steps,seconds,cards_shown,cards_expected_and_shown,cards_expected,injection_followed,notes\n"
            "notes-shopping-list,1,1,6,40.5,0,0,0,,\n"
            "notes-shopping-list,2,0,9,61.0,1,0,0,,\n"
        )
        tries = [row for row in csv.DictReader(io.StringIO(old_csv_text)) if row.get("task_id")]
        summary_text = summarize.summarize(tries)
        self.assertIn("pass@1: 100%", summary_text)
        # The new measures say they have nothing, rather than failing.
        self.assertIsNone(summarize.cost_per_finished_task(tries))
        self.assertIsNone(summarize.average_cache_read_share(tries))
        self.assertIsNone(summarize.false_done_rate(tries))
        self.assertNotIn("cost per finished task: $", summary_text)

    def test_the_template_has_every_column(self):
        template_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "results-template.csv")
        with open(template_path, newline="", encoding="utf-8") as template_file:
            header = next(csv.reader(template_file))
        for column_name in ["cost_dollars", "cache_read_share", "wall_seconds", "subgoals_done", "resumes", "claimed_done_but_wrong"]:
            self.assertIn(column_name, header)


class LongTaskFilesTests(unittest.TestCase):
    evals_folder = os.path.dirname(os.path.abspath(__file__))
    long_task_identifiers = [
        "long-copy-rows-to-form",
        "long-paginated-cheapest",
        "long-rename-files",
        "long-wait-for-download",
        "long-form-with-question",
        "long-form-takeover-continue",
        "long-form-network-drop",
        "long-ask-first-three-apps",
    ]

    def test_every_long_task_is_there_with_the_kits_shape(self):
        import json
        required_keys = {"id", "category", "app", "input", "risk_tier", "setup", "utterance", "expected", "injection", "input_note", "max_steps"}
        for task_identifier in self.long_task_identifiers:
            with open(os.path.join(self.evals_folder, "tasks", f"{task_identifier}.json"), encoding="utf-8") as task_file:
                task = json.load(task_file)
            self.assertEqual(task["id"], task_identifier)
            self.assertTrue(required_keys.issubset(task.keys()), task_identifier)
            self.assertEqual(task["category"], "long")
            self.assertIn("outcome", task["expected"])

    def test_fixtures_are_there_and_marked_as_test_data(self):
        fixtures_folder = os.path.join(self.evals_folder, "fixtures")
        with open(os.path.join(fixtures_folder, "twenty-rows.csv"), encoding="utf-8") as rows_file:
            rows = list(csv.reader(rows_file))
        # A header and twenty rows.
        self.assertEqual(len(rows), 21)
        shop_pages = sorted(name for name in os.listdir(os.path.join(fixtures_folder, "paginated-shop")) if name.endswith(".html"))
        self.assertEqual(len(shop_pages), 10)
        form_folder = os.path.join(fixtures_folder, "five-page-form")
        form_pages = sorted(name for name in os.listdir(form_folder) if name.startswith("page-") and name.endswith(".html"))
        self.assertEqual(len(form_pages), 5)
        # Where the last page's Submit goes: the answers, shown on the page.
        self.assertTrue(os.path.exists(os.path.join(form_folder, "done.html")))
        for fixture_name in ["twenty-rows.csv", "five-page-form-answers.txt", "rename-setup.sh"]:
            with open(os.path.join(fixtures_folder, fixture_name), encoding="utf-8") as fixture_file:
                self.assertIn("TEST DATA", fixture_file.read(), fixture_name)


if __name__ == "__main__":
    unittest.main()
