# A merge queue from classic branch protection: issue #1943

Evidence for [#1943](https://github.com/joshjhall/librarian/issues/1943): what GitHub
reports for a queue that classic branch protection sets up, and what `delivery-policy.sh`
and `librarian-setup.sh detect` do with it.

## VERIFIED: live, GitHub, read-only (2027-01-01)

**The rules endpoint does not report such a queue. GraphQL does.**

```text
$ gh api --paginate repos/bevyengine/bevy/rules/branches/main
[]
$ gh api repos/bevyengine/bevy/branches/main --jq '{protected,enabled:.protection.enabled}'
{"enabled":true,"protected":true}
$ gh api graphql -f o=bevyengine -f n=bevy -f b=main -f query='query($o:String!,$n:String!,$b:String!){repository(owner:$o,name:$n){mergeQueue(branch:$b){configuration{mergeMethod}}}}'
{"data":{"repository":{"mergeQueue":{"configuration":null}}},"errors":[{"type":"FORBIDDEN","path":["repository","mergeQueue","configuration"],"extensions":{"saml_failure":false,"ip_allow_list_failure":false},"locations":[{"line":1,"column":92}],"message":"Resource not accessible by integration"}]}
gh: Resource not accessible by integration        (exit 1)
```

`servo/servo@main` gave the same three answers. `joshjhall/librarian@main`, which has no
queue, gave `{"data":{"repository":{"mergeQueue":null}}}` and exit 0.

The default branches of 108 public repos were asked. 49 have a queue by GraphQL. Every
queue that the rules left out was on a branch with classic protection on. Some of those
branches have other rules too, such as `MetaMask/core@main`, so a list of rules that is
not empty is no sign that the queue is in it.

That classic protection set up these queues is inferred: the branch has a queue, no rule
names one, and classic protection is on. Only an admin of those repos can read the
protection itself.

**Both tools, run against those repos.** In a throwaway clone with `merge.method = "merge"`.
The token cannot see another repo's merge buttons, so a `gh` wrapper answered that one
call with all three on. Every other answer is GitHub's.

```text
== bevyengine/bevy@main    (servo/servo@main: the same)
delivery-policy: main has a GitHub merge queue, but this token may not read how it merges, so cannot tell whether merge.method = "merge" is allowed
exit 3
setup: {"value":null,"unknown":"main has a merge queue, but this token cannot read how it merges"}
       recommended: null

== rust-lang/cargo@master  (its queue is in the rules)
method=merge  flag=--merge  source=config
exit 0
setup: {"value":["merge"]}  recommended: merge
```

Without the wrapper, `joshjhall/librarian@main` with `merge.method = "squash"` is allowed,
exit 0, and setup recommends squash.

## NOT OBSERVED

- **A classic queue whose method can be read.** The token here is an app's, and it was
  refused `configuration` on every queue. The cases that compare the method use canned
  answers, with the field and enum names from GitHub's GraphQL schema.
- **A queue made for this test.** No setting of any repo was changed.

To check the first with a token that may read it, run the GraphQL query above on a repo
with a classic queue, then `delivery-policy.sh merge-method --base origin/BRANCH` with the
same method configured (exit 0) and with another (exit 1).
