"""Unit tests for plugins/workflow/scripts/lane_forge.py (#1777)."""

from __future__ import annotations

import pytest
from lane_helpers import BEFORE, HEAD, LATER, START, FakeForge, lf, pull, run, tm


@pytest.fixture
def forge():
    return FakeForge()


def test_a_merged_pull_is_read_with_its_checks(forge):
    forge.pulls[7] = [pull()]
    branch = lf.read_branch(forge, 7)
    assert not branch.exists
    assert (branch.pull.number, branch.pull.state) == (40, "merged")
    assert (branch.pull.head, branch.pull.merge_commit) == (HEAD, "b" * 40)
    assert branch.pull.ended == tm.parse_time(LATER)
    assert branch.pull.checks["nodes"] == [run()]


def test_no_pull_and_a_live_branch(forge):
    forge.branches.add(7)
    assert lf.read_branch(forge, 7) == lf.Branch(exists=True, pull=None)


def test_the_newest_pull_of_this_repository_counts(forge):
    fork = pull(99, isCrossRepository=True)
    forge.pulls[7] = [pull(41, "OPEN"), pull(40), fork]
    found = lf.read_branch(forge, 7).pull
    assert (found.number, found.state, found.ended) == (41, "open", None)


def test_only_forks_reads_as_no_pull_unless_ours_may_be_on_another_page(forge):
    forge.pulls[7] = [pull(99, isCrossRepository=True)]
    assert lf.read_branch(forge, 7).pull is None
    page = {"totalCount": 21, "nodes": forge.pulls[7]}
    with pytest.raises(tm.MetaError, match="all from forks"):
        lf._newest(page, "feature/issue-7")


def test_checks_of_another_commit_are_not_the_heads(forge):
    stale = pull()
    stale["headRefOid"] = "c" * 40
    forge.pulls[7] = [stale]
    with pytest.raises(tm.MetaError, match="not its head"):
        lf.read_branch(forge, 7)


def test_a_head_without_checks(forge):
    bare = pull()
    bare["commits"]["nodes"][0]["commit"]["statusCheckRollup"] = None
    forge.pulls[7] = [bare]
    assert lf.read_branch(forge, 7).pull.checks is None


def test_an_odd_answer_is_an_error_not_an_absent_pull(forge):
    forge.pulls[7] = [{"number": 40}]
    with pytest.raises(tm.MetaError, match="unexpected answer"):
        lf.read_branch(forge, 7)


def test_many_branches_take_one_query_and_no_checks(forge):
    light = pull(50, "CLOSED")
    del light["commits"]
    forge.pulls[8] = [light]
    found = lf.read_branches(forge, [8, 7, 8])
    assert len(forge.queries) == 1
    assert "statusCheckRollup" not in forge.queries[0]
    assert found[7].pull is None
    assert (found[8].pull.state, found[8].pull.checks) == ("closed", None)
    assert lf.read_branches(forge, []) == {} and len(forge.queries) == 1


def issue(number, created):
    return {"number": number, "title": f"t{number}", "createdAt": created}


def test_new_issues_stop_at_the_start_of_the_run(forge):
    forge.issues_new = [issue(9, LATER), issue(8, START), issue(7, BEFORE)]
    found = lf.new_issues(forge, tm.parse_time(START))
    assert [i.number for i in found] == [8, 9], "oldest first, the start included"


def test_an_odd_issue_is_an_error_not_an_absent_one(forge):
    forge.issues_new = [{"number": 9}]
    with pytest.raises(tm.MetaError, match="unexpected answer"):
        lf.new_issues(forge, tm.parse_time(START))


class Pages(FakeForge):
    def query(self, fields, partial=False):
        page = super().query(fields)
        page["issues"]["pageInfo"] = {"hasNextPage": True, "endCursor": 'c"1'}
        return page


def test_new_issues_are_read_across_pages():
    pages = [[issue(9, LATER), issue(8, LATER)], [issue(7, LATER), issue(6, BEFORE)]]

    class TwoPages(Pages):
        def query(self, fields, partial=False):
            self.issues_new = pages[len(self.queries)]
            return super().query(fields)

    found = lf.new_issues(TwoPages(), tm.parse_time(START))
    assert [i.number for i in found] == [7, 8, 9]


def test_new_issues_never_cuts_a_long_list_silently():
    forge = Pages()
    forge.issues_new = [issue(9, LATER)]
    with pytest.raises(tm.MetaError, match="not all were read"):
        lf.new_issues(forge, tm.parse_time(START))
    assert len(forge.queries) == lf.ISSUE_PAGES
    assert r'after:"c\"1"' in forge.queries[1]
