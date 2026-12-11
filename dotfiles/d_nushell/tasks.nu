# Whether `token` can be part of a task filter (id, id range, uuid, +tag/-tag or attribute:value).
def is-filter-token [token: string] {
    $token =~ '^(\d+(-\d+)?|[0-9a-f]{8}(-[0-9a-f]{4}){0,4}|[+-]\w+|\w+:\S*)$'
}

# `task create-branch <id>`: create and switch to a git branch for a single task, off a fresh main.
# Named like the jira tooling (`<KEY>_roy_<summary>`, see `create-branch-name` in jira.nu) when the task
# has a `jira` key; otherwise just the slugified description.
def "task create-branch" [filter: list<string>] {
    if ($filter | length) != 1 {
        error make {msg: "Give exactly one task id or uuid."}
    }
    let tasks = ^meghnaad rc.hooks=off rc.verbose=nothing ...$filter export | from json
    if ($tasks | length) != 1 {
        error make {msg: $"Expected exactly one matching task, found ($tasks | length)."}
    }
    let t = $tasks | first
    let key = $t | get -o jira | default ""
    let branch_name = if ($key | is-empty) {
        $t.description
        | str replace -a -r '\W+' "-"
        | str trim -c "-"
        | str lowercase
        | str substring 0..50
        | str trim -c "-"
    } else {
        create-branch-name $key $t.description
    }
    print $"Creating git branch: ($branch_name)"
    ^git switch main
    ^git pull
    ^git switch -c $branch_name
}

# Create Jira issues for existing taskwarrior tasks, store the key in their `jira` UDA and tag them +jira.
# Usage: jira tw import [--epic <EPIC-KEY>] <taskid>...
#   e.g. `jira tw import 5`, `jira tw import -e FUL-12 5 7` or `jira tw import +work` (any task filter)
# With --epic, each created issue is also added to that epic, and its task moves to the epic's project (FUL.WME).
# Tasks that already have a jira key (or are completed/deleted) are skipped.
def "jira tw import" [--epic(-e): string, ...filter: string] {
    if ($filter | is-empty) {
        error make {
            msg: "Give a task filter (ids, uuids, tags...); refusing to import everything."
        }
    }

    ^meghnaad sync o> /dev/null

    # Hooks are off so the on-add/on-modify jira hooks don't interfere.
    let tw = [rc.hooks=off rc.verbose=nothing rc.confirmation=no]
    let tasks = ^meghnaad ...$tw ...$filter export | from json
    let todo = $tasks | where {|t|
            ($t.status in [pending waiting]) and (($t | get -o jira | default "") | is-empty)
        }

    let skipped = ($tasks | length) - ($todo | length)
    if $skipped > 0 {
        print $"Skipping ($skipped) task\(s\) that are already linked or not open."
    }

    let me = ^jira me | str trim
    let imported = $todo | each {|t|
            let body = $t | get -o details | default ""
            # The body goes in on stdin, even empty: jira-cli reads a piped stdin and would wait on an open one.
            let res = $body | ^jira issue create --raw --no-input --assignee $me -t Task -s $t.description --template - | complete
            if $res.exit_code != 0 {
                print -e $"(ansi red_bold)Failed to create issue for '($t.description)':(ansi reset) ($res.stderr | str trim)"
                return null
            }
            let key = $res.stdout | from json | get key
            ^meghnaad ...$tw $t.uuid modify $"jira:($key)" +jira o> /dev/null
            print $"Created ($key) for '($t.description)'"
            if $epic != null {
                let added = ^jira epic add $epic $key | complete
                if $added.exit_code == 0 {
                    print $"  added ($key) to epic ($epic)"
                    jira-tw-set-project $key
                } else {
                    print -e $"(ansi red_bold)  could not add ($key) to epic ($epic):(ansi reset) ($added.stderr | str trim)"
                }
            }
            { id: $t.id, jira: $key, description: $t.description }
        } | compact

    ^meghnaad sync o> /dev/null
    $imported
}

# Taskwarrior tag for a Jira issue type; unlisted types get their slugified name.
const JIRA_TYPE_TAGS = {
    "bug": "bugfix"
    "story": "feature"
    "feature request": "feature"
    "task": "task"
    "epic": "epic"
    "sub-task": "subtask"
}

def jira-type-tag [type: string] {
    let name = $type | str lowercase
    $JIRA_TYPE_TAGS | get -o $name | default ($name | str replace -a -r '\W+' "-" | str trim -c "-")
}

# Create taskwarrior tasks from Jira issues. The reverse of `jira tw import`.
# Usage: jira tw pull [--dry-run] <KEY>...
#        jira tw pull [--dry-run] --epic <EPIC-KEY> [--mine] [--sprint]
#        jira tw pull [--dry-run] --mine [--sprint]
#        jira tw pull [--dry-run] --sprint
#   e.g. `jira tw pull FUL-3560 FUL-3569`, `jira tw pull -e FUL-12 -m`, `jira tw pull -s`
# Each task gets: description = summary, `jira` UDA = key, `details` UDA = Jira description,
# project = key prefix plus its epic's code (FUL, or FUL.WME: jira-tw-project), due = the end of the Jira due date,
# progressState = the Kanban column for its Jira status (jira-tw-state: In Progress -> in_progress, ...),
# and the tags +jira plus one for the issue type
# (Bug -> +bugfix, Story/Feature Request -> +feature, Task -> +task, Epic -> +epic, Sub-task -> +subtask).
# Only my issues and no epics, unless keys are given: someone else's issue or an epic comes in only by its key.
# --epic pulls my child issues of the epic that are not done; --mine alone pulls all my issues that are not
# done (with --epic or --sprint it changes nothing); --sprint limits to open sprints. Keys can't be combined
# with these.
# Issues that already have a task (any status except deleted) are skipped, as are done issues.
def "jira tw pull" [
    --epic(-e): string
    --mine(-m)
    --sprint(-s)
    --dry-run(-n)
    ...keys: string
] {
    if ($keys | is-empty) and $epic == null and not $mine and not $sprint {
        error make {msg: "Give issue keys, --epic, --mine or --sprint."}
    }
    if (not ($keys | is-empty)) and ($epic != null or $mine or $sprint) {
        error make {msg: "Issue keys can't be combined with --epic, --mine or --sprint."}
    }
    let keys = $keys | each { str uppercase }
    let epic = $epic | default "" | str uppercase
    let bad = $keys | append (if ($epic | is-empty) { [] } else { [$epic] }) | where {|k| $k !~ '^[A-Z][A-Z0-9]*-\d+$' }
    if not ($bad | is-empty) {
        error make {msg: $"Not Jira issue keys: ($bad | str join ', ')"}
    }

    let jql = if ($keys | is-empty) {
        [
            "statusCategory != Done"
            "issuetype != Epic"
            (if ($epic | is-empty) { null } else { $"parent = ($epic)" })
            $"assignee = \"((^jira me | str trim))\""
            (if $sprint { "sprint in openSprints()" } else { null })
        ] | compact | str join " AND "
    } else {
        $"key in \(($keys | str join ',')\)"
    }

    if not $dry_run { ^meghnaad sync o> /dev/null }

    # Hooks are off while reading so only real tasks are listed.
    let existing = (
            ^meghnaad rc.hooks=off rc.verbose=nothing jira.any: export
            | from json
            | where status != deleted
            | get jira
        )

    let issues = jira-rest-search $jql "summary,issuetype,status,duedate,description,parent"
    let found = $issues | get key
    for k in ($keys | where {|k| $k not-in $found }) {
        print -e $"(ansi red_bold)($k) not found in Jira.(ansi reset)"
    }

    let added = $issues | each {|issue|
            let f = $issue.fields
            if $issue.key in $existing {
                print $"Skipping ($issue.key): already has a task."
                return null
            }
            if ($f.status.statusCategory.key == "done") {
                print $"Skipping ($issue.key): already done in Jira."
                return null
            }
            let type_tag = jira-type-tag $f.issuetype.name
            let details = $f.description? | default "" | str trim
            let attrs = [
                $"jira:($issue.key)"
                $"project:(jira-tw-project $issue)"
                "+jira"
                $"+($type_tag)"
            ]
            # A bare date is that day's midnight in Taskwarrior; the ticket is due by the end of the day.
            | append (if $f.duedate? == null { [] } else { [$"due:($f.duedate)T23:59:59"] })
            | append (jira-tw-state $f.status.name | if ($in | is-empty) { [] } else { [$"progressState:($in)"] })
            | append (if ($details | is-empty) { [] } else { [$"details:($details)"] })

            if $dry_run {
                print $"Would add ($issue.key) [+($type_tag)]: ($f.summary)"
            } else {
                # Hooks stay on so the usual auto-tagging applies; the on-add jira hook ignores
                # tasks that already have a key. `--` keeps the summary from being parsed as filters.
                let res = ^meghnaad rc.verbose=nothing rc.confirmation=no add ...$attrs -- $f.summary | complete
                if $res.exit_code != 0 {
                    print -e $"(ansi red_bold)Failed to add ($issue.key):(ansi reset) ($res.stderr | str trim)"
                    return null
                }
                print $"Added ($issue.key) [+($type_tag)]: ($f.summary)"
            }
            { jira: $issue.key, type: $type_tag, description: $f.summary }
        } | compact

    if not $dry_run { ^meghnaad sync o> /dev/null }
    $added
}

# The Taskwarrior project a Jira issue's task belongs in: FUL, or FUL.<code> under an epic (jira-tw-project,
# EPIC_CODES_FILE). For anything that files a task for a ticket.
# Usage: jira tw project FUL-3596    # FUL.WME
def "jira tw project" [key: string] {
    let issue = jira-rest-search $"key = ($key | str uppercase)" "parent" | get -o 0
    if $issue == null { error make {msg: $"($key) not found in Jira."} }
    jira-tw-project $issue
}

# Moves open Jira tasks to the project the convention gives them (jira-tw-project): lists each task whose project
# would change, old -> new, and asks before changing them (--yes doesn't ask). A task whose issue Jira can't find is
# left alone.
# Usage: jira tw reproject [--yes]
def "jira tw reproject" [--yes(-y)] {
    ^meghnaad sync o> /dev/null
    let tw = [rc.hooks=off rc.verbose=nothing rc.confirmation=no rc.bulk=0]
    let tasks = (
        ^meghnaad export -f json -F uuid,jira,project,description,status rc.hooks=off rc.verbose=nothing jira.any:
        | from json
        | where status in [pending waiting]
    )
    if ($tasks | is-empty) { return }
    let issues = jira-rest-search $"key in \(($tasks | get jira | uniq | str join ',')\)" "parent"
    let moves = $tasks | each {|t|
        let issue = $issues | where key == $t.jira | get -o 0
        if $issue == null { return null }
        let project = (jira-tw-project $issue)
        if ($t.project? == $project) { null } else {
            {jira: $t.jira, from: ($t.project? | default ""), to: $project, description: $t.description, uuid: $t.uuid}
        }
    } | compact
    if ($moves | is-empty) {
        print "Every open Jira task is already in its project."
        return
    }
    print ($moves | reject uuid | table)
    if not (fulbot-confirm $"Move these ($moves | length) task\(s\)?" $yes) { return }
    for m in $moves { ^meghnaad ...$tw $m.uuid modify $"project:($m.to)" o> /dev/null }
    ^meghnaad sync o> /dev/null
    print $"Moved ($moves | length) task\(s\)."
}

# Matches the annotation `fulbot today` leaves on a task ("2026-11-30 today: finish + PR"), so a new one replaces it.
const TODAY_ANNOTATION = '^\d{4}-\d{2}-\d{2} today: '

# The sidekick.nvim tool `fulbot today`'s agents run as, the work setup's Claude (`claude_f` in the nvim config), so
# <leader>aa in a repository offers that repository's agent; and where sidekick keeps its session state.
const SIDEKICK_TOOL = "claude_f"
const SIDEKICK_STATE_DIR = "~/.local/state/nvim/sidekick"

# sidekick.nvim's name for the session of `tool` in directory `cwd` (absolute, no trailing slash), which its zellij
# session goes by: the tool, a space, and the start of the directory's sha256, 16 characters with the tool.
def sidekick-session-name [tool: string, cwd: string] {
    $"($tool) ($cwd | hash sha256 | str substring 0..<(16 - ($tool | str length)))"
}

# `text` as a KDL string literal.
def kdl-string [text: string] {
    let body = (
        $text
        | str replace -a '\' '\\'
        | str replace -a '"' '\"'
        | str replace -a "\r" ""
        | str replace -a "\n" '\n'
        | str replace -a "\t" '\t'
    )
    $'"($body)"'
}

# Hands `prompt` to the sidekick.nvim session of SIDEKICK_TOOL in directory `cwd`, the one <leader>aa there toggles.
# A running session gets the prompt pasted into Claude's input and not sent: it waits there for me to read and submit.
# Otherwise the session is started in the background the way sidekick starts one (a state file, so sidekick lists it,
# and a layout, in SIDEKICK_STATE_DIR), with Claude (work setup) already working on the prompt under a new session id.
# Returns {session, started, session_id}; session_id is null for a running session.
def sidekick-hand-off [cwd: string, prompt: string] {
    let cwd = $cwd | path expand
    let name = (sidekick-session-name $SIDEKICK_TOOL $cwd)
    let listed = ^zellij list-sessions -n | complete | get stdout | lines | where {|l| $l starts-with $"($name) [" }
    if ($listed | where {|l| $l !~ 'EXITED' } | is-not-empty) {
        let pane = (
            ^zellij -s $name action list-panes -c --json
            | from json
            | where {|p|
                (not $p.is_plugin) and (not $p.exited) and ($p.terminal_command? | default "" | split row " " | first) == "claude"
            }
            | get -o 0
        )
        if $pane == null { error make {msg: $"zellij session ($name) has no running Claude pane to hand the prompt to."} }
        ^zellij -s $name action paste --pane-id $"terminal_($pane.id)" $prompt
        return {session: $name, started: false, session_id: null}
    }
    if ($listed | is-not-empty) { ^zellij delete-session $name | complete | ignore }

    let state_dir = $SIDEKICK_STATE_DIR | path expand
    mkdir $state_dir
    let session_id = (random uuid)
    {tool: $SIDEKICK_TOOL, cwd: $cwd} | to json -r | save -f ($state_dir | path join $"($name).json")
    let layout = $state_dir | path join $"zellij-layout-($name).kdl"
    [
        "layout {"
        $"    pane command=\"claude\" cwd=(kdl-string $cwd) {"
        "      borderless true"
        "      focus true"
        $"      name \"($SIDEKICK_TOOL)\""
        "      close_on_exit true"
        $"      args \"--session-id\" \"($session_id)\" (kdl-string $prompt)"
        "   }"
        "}"
        "session_serialization false"
    ] | str join "\n" | save -f $layout
    # Started from outside any zellij session: inside one, zellij would add the layout to it as a tab instead.
    with-env (ai-setup-env fulflld) {
        hide-env -i ZELLIJ ZELLIJ_SESSION_NAME ZELLIJ_PANE_ID
        cd $cwd
        ^zellij attach --create-background $name options --default-layout $layout
    }
    {session: $name, started: true, session_id: $session_id}
}

# The prompt for the agent doing today's share of ticket `row` (a plan row from sprint-schedule with work today) in
# repository `repo`. `repos` maps each ticket to all its repositories, to say which have separate sessions.
def fulbot-agent-prompt [repo: string, row: record, repos: record] {
    let what = if $row.today == "finish + PR" {
        "finish it and open its PR today"
    } else if $row.today == "finish + commit" {
        $"finish it and commit it today; its PR is due ($row.pr_date), so leave the PR for then"
    } else {
        $"get it to about ($row.today | str replace 'reach ' '') today \(it is at ($row.done)\); its PR is due ($row.pr_date), so no PR yet"
    }
    let others = $repos | get $row.ticket | where {|x| $x != $repo }
    let also = if ($others | is-empty) { "" } else { $" Its ($others | str join ', ') work has its own session." }
    [
        $"Today's next ticket in ($repo), from `fulbot today`: ($row.ticket) \"($row.title)\". ($what | str capitalize).($also)"
        ""
        "Work it through my usual ticket workflow. When you stop, tick the checklist in its task's agent_log as far as you got (all of it when finished), so the next plan sees its progress. Leave its todo alone: that one is mine."
    ] | str join "\n"
}

# The day's hand-offs file in sprint folder `sprint_dir`: one record per ticket handed to a repository's agent that day
# ({ticket, title, repo, today, pr_date, session, at}), so a later run the same day hands each repository its next
# ticket instead of the same one again.
def fulbot-handed-file [sprint_dir: string, day: datetime] {
    $sprint_dir | path join $"handed-($day | format date '%Y-%m-%d').json"
}

# Where `fulbot today` keeps its record: a folder per sprint (by id, with sprint.json), and in it one per run, named by
# its start time, holding run.log (everything the run printed and asked, timestamped), agents.json (the Claude sessions
# it started or handed prompts to) and transcripts/ (copies of those sessions' Claude transcripts).
const FULBOT_TODAY_DIR = "~/.local/state/fulbot/today"

# Appends `text` to the run log `log`, each line timestamped, and prints it (on stderr with --err).
def fulbot-say [log: string, text: string, --err(-e)] {
    if $err { print -e $text } else { print $text }
    let stamp = date now | format date "%Y-%m-%dT%H:%M:%S%:z"
    $text | ansi strip | lines | each {|l| $"($stamp) ($l)\n" } | str join | save --append $log
}

# Keeps `fulbot today`'s record (FULBOT_TODAY_DIR) to the current sprint and the one before it: removes the folders of
# older sprints, then copies each kept run's Claude transcripts (work setup) into its transcripts/, refreshing copies
# that have grown since. A session known by id is found by its id; a running one that was handed a prompt by its
# directory, as every transcript there that changed after the run.
# Usage: fulbot today archive
def 'fulbot today archive' [] {
    let root = $FULBOT_TODAY_DIR | path expand
    if not ($root | path exists) { return }
    let sprints = ls $root | where type == dir | insert id { $in.name | path basename | into int } | sort-by id --reverse
    for old in ($sprints | skip 2) { rm -r $old.name }
    let projects = $AI_SETUPS.fulflld | path expand | path join projects
    for sprint in ($sprints | first 2) {
        for run in (ls $sprint.name | where type == dir) {
            let agents_file = $run.name | path join agents.json
            if not ($agents_file | path exists) { continue }
            let dest = $run.name | path join transcripts
            mkdir $dest
            for a in (^cat $agents_file | from json) {
                let files = if $a.session_id? != null {
                    glob $"($projects)/*/($a.session_id).jsonl"
                } else {
                    let dir = $projects | path join ($a.cwd | str replace -ra '[^A-Za-z0-9]' '-')
                    glob $"($dir)/*.jsonl" | where {|f| (ls $f | get 0.modified) >= ($a.at | into datetime) }
                }
                for f in $files { cp --update $f $dest }
            }
        }
    }
}

# Today's share of my sprint work, so every ticket's PR is open by one working day before the sprint ends without
# all of them opening at once. It starts from Jira: my sprint tickets that are not done, and each one's own PRs among
# those Jira links to it (my-sprint-tickets). Those without a PR and not yet in review (a ticket whose work went into
# another ticket's PR) are sized from their Story Points (DAYS_PER_POINT) minus their task's
# progress, and the total is spread evenly over the working days left (working-days, today included). In rank order,
# each ticket's PR date is the day that even pace finishes it; today says whether to finish a ticket and open its PR,
# or how far to get one that runs past today. One due tomorrow that today gets to FINISH_TODAY_FROM% or more is
# finished and committed today instead, its PR left for tomorrow.
# Tickets without a description or Story Points can first be enriched in a `fulbot enrich` session (--no-enrich skips
# that); ones still without points are listed as unsized and left out. A ticket to plan with no task yet is pulled in
# with `jira tw pull`; a ticket that has a PR and no task is ignored.
# After the table it asks before updating Taskwarrior: each planned task's due date becomes its PR date, a task with
# work today is scheduled today with an annotation saying what (replacing the one from an earlier run), and a task
# whose `vcs` misses a PR link Jira has gets it added, and a task in another Kanban column than its ticket's Jira status
# is moved to that one (jira-tw-state; Jira is not touched). Then it asks before handing today's work to agents: one Claude
# session (work setup) per repository the tickets are in (ticket-repos), the sidekick.nvim session <leader>aa toggles
# there (sidekick-hand-off), each given only the first ticket in rank order it was not already handed today
# (fulbot-handed-file); run it again for the next one. A new session starts on its prompt; a running one gets it typed
# in but not sent.
# Each run is recorded under FULBOT_TODAY_DIR, kept for this sprint and the last (`fulbot today archive`).
# --yes answers every question yes.
# Usage: fulbot today [--yes] [--no-enrich]
def 'fulbot today' [--yes(-y), --no-enrich(-N)] {
    let sprint = (jira-sprint-window)
    let started_at = date now
    let today = $started_at | format date "%Y-%m-%d" | into datetime
    let target = working-days ($sprint.end - 30day) ($sprint.end - 1day) | last
    let days = (working-days $today $target)

    let sprint_dir = $FULBOT_TODAY_DIR | path expand | path join ($sprint.id | into string)
    let run_dir = $sprint_dir | path join ($started_at | format date "%Y-%m-%dT%H-%M-%S")
    mkdir $run_dir
    $sprint | to json | save -f ($sprint_dir | path join sprint.json)
    let log = $run_dir | path join run.log
    let agents_file = $run_dir | path join agents.json
    [] | to json | save -f $agents_file
    let record_agent = {|agent| ^cat $agents_file | from json | append $agent | to json | save -f $agents_file }
    let ask = {|question|
        let answer = (fulbot-confirm $question $yes)
        fulbot-say $log $"? ($question) (if $answer { 'yes' } else { 'no' })"
        $answer
    }
    fulbot today archive

    let mine = (my-sprint-tickets)
    let with_pr = $mine | where {|t| $t.prs | is-not-empty }
    # A ticket already in review needs no work planned, even when its work went into another ticket's PR.
    let to_plan = {|tickets| $tickets | where {|t| ($t.prs | is-empty) and (jira-tw-state $t.status) not-in [review product_review] } }
    mut open = (do $to_plan $mine)

    let thin = $open | where {|t| $t.points == null or not $t.described }
    if (not $no_enrich) and ($thin | is-not-empty) {
        fulbot-say -e $log $"Missing a description or Story Points: ($thin | get key | str join ', ')"
        if (do $ask "Enrich them in a fulbot enrich session?") {
            let session_id = (random uuid)
            do $record_agent {kind: enrich, cwd: (pwd), session_id: $session_id, tickets: ($thin | get key), at: (date now)}
            fulbot-say $log $"Enrich session ($session_id) started."
            fulbot enrich --session-id $session_id ...($thin | get key)
            fulbot-say $log "Enrich session ended."
            $open = (do $to_plan (my-sprint-tickets))
        }
    }

    let unsized = $open | where {|t| ($DAYS_PER_POINT | get -o ($t.points | default "" | into string)) == null }
    let sized = $open | where key not-in ($unsized | get key)

    # Hooks are off while reading so only real tasks are listed (as in `jira tw pull`).
    let read_tasks = {||
        ^meghnaad export -f json -F uuid,jira,progress,progressState,vcs,annotations,status rc.hooks=off rc.verbose=nothing jira.any:
        | from json
        | where status not-in [deleted completed]
    }
    let missing = $sized | get key | where {|k| $k not-in (do $read_tasks | get jira) }
    if ($missing | is-not-empty) {
        fulbot-say $log $"Pulling tasks for ($missing | str join ', ')."
        jira tw pull ...$missing | ignore
    }
    let tasks = (do $read_tasks)

    # A task for a ticket with a PR whose vcs misses one of the links Jira has; no task means nothing to do.
    let vcs_updates = $with_pr | each {|t|
        let task = $tasks | where jira == $t.key | get -o 0
        if $task == null { return null }
        let have = $task | get -o vcs | default "" | lines | str trim | where {|l| $l != "" }
        let add = $t.prs | where {|u| $u not-in $have }
        if ($add | is-empty) { null } else { {ticket: $t.key, uuid: $task.uuid, add: $add, vcs: ($have | append $add)} }
    } | compact

    # A task in another Kanban column than its ticket's Jira status; a status off the board changes nothing.
    let state_updates = $mine | each {|t|
        let state = (jira-tw-state $t.status)
        if $state == null { return null }
        $tasks | where jira == $t.key | where {|k| ($k.progressState? | default "") != $state } | each {|k|
            {ticket: $t.key, uuid: $k.uuid, from: ($k.progressState? | default "" | if ($in | is-empty) { "todo" } else { $in }), to: $state, status: $t.status}
        }
    } | compact | flatten

    let work = $sized | each {|t|
        let task = $tasks | where jira == $t.key | get -o 0
        let progress = $task | get -o progress | default 0 | math round
        let full = $DAYS_PER_POINT | get ($t.points | into string)
        {
            key: $t.key
            summary: $t.summary
            points: $t.points
            progress: $progress
            full_days: $full
            remaining: ($full * (1 - $progress / 100))
            uuid: ($task | get -o uuid)
        }
    }
    let total = $work | get -o remaining | append 0 | math sum
    let pace = $total / ([($days | length) 1] | math max)
    if ($days | is-empty) {
        fulbot-say -e $log $"[WARN] The target day \(($target | format date '%a %d %b')\) has passed; everything is due today."
    }
    if $pace > 1 {
        fulbot-say -e $log $"[WARN] ($total | math round -p 1)d of work in ($days | length) working days: more than a day's work each day."
    }
    let plan = (sprint-schedule $work $days $today)

    fulbot-say $log $"($sprint.name): ends ($sprint.end | format date '%a %d %b'), target ($target | format date '%a %d %b'), ($days | length) working days left, ($pace | math round -p 2)d of work per day"
    fulbot-say $log (if ($plan | is-empty) { "Nothing to plan: no sized ticket is without a PR." } else { $plan | reject uuid due title | table | into string })
    if ($with_pr | is-not-empty) { fulbot-say $log $"($with_pr | length) ticket\(s\) already have a PR in Jira." }
    if ($unsized | is-not-empty) {
        fulbot-say $log $"Unsized, left out: ($unsized | each {|t| $'($t.key) [($t.points | default "no points")]' } | str join ', ')"
    }
    for v in $vcs_updates { fulbot-say $log $"($v.ticket): vcs is missing ($v.add | str join ', ')" }
    for u in $state_updates { fulbot-say $log $"($u.ticket): task is in ($u.from), Jira is in ($u.status)" }

    let planned = $plan | where uuid != null
    if ($planned | is-not-empty) or ($vcs_updates | is-not-empty) or ($state_updates | is-not-empty) {
        let question = [
            (if ($planned | is-empty) { null } else { $"set due dates for ($planned | length) task\(s\)" })
            (if ($vcs_updates | is-empty) { null } else { $"add PR links to ($vcs_updates | length)" })
            (if ($state_updates | is-empty) { null } else { $"move ($state_updates | length) to their Jira column" })
        ] | compact | str join ", "
        if (do $ask $"In Taskwarrior, ($question)?") {
            let tw = [rc.confirmation=no rc.verbose=nothing rc.bulk=0]
            let stamp = $today | format date "%Y-%m-%d"
            for p in $planned {
                let attrs = [$"due:($p.due)"] | append (if ($p.today | is-empty) { [] } else { ["scheduled:today"] })
                ^meghnaad ...$tw $p.uuid modify ...$attrs
                let old = $tasks | where uuid == $p.uuid | get -o 0.annotations | default [] | get -o description
                for note in ($old | where {|d| $d =~ $TODAY_ANNOTATION }) { ^meghnaad ...$tw $p.uuid denotate -- $note }
                if ($p.today | is-not-empty) { ^meghnaad ...$tw $p.uuid annotate -- $"($stamp) today: ($p.today)" }
            }
            # The links go one to a line; task keeps a value's newlines only when it is quoted inside the argument.
            for v in $vcs_updates { ^meghnaad ...$tw $v.uuid modify $"vcs:\"($v.vcs | str join "\n")\"" }
            # Hooks off: Jira is already there, and the on-modify hook would move it again.
            for u in $state_updates { ^meghnaad ...$tw rc.hooks=off $u.uuid modify $"progressState:($u.to)" }
            ^meghnaad sync o> /dev/null
            fulbot-say $log "Taskwarrior updated."
        }
    }

    let doing = $plan | where today != ""
    if ($doing | is-empty) { return }
    let repos = (ticket-repos ($doing | get ticket))
    let clones = (fulflld-repos)
    let handed_file = (fulbot-handed-file $sprint_dir $today)
    let handed = if ($handed_file | path exists) { ^cat $handed_file | from json } else { [] }
    let handoffs = $repos | values | flatten | uniq | each {|repo|
        let path = $clones | where name == $repo | get -o 0.path
        if $path == null {
            fulbot-say -e $log $"[WARN] No clone of ($repo) under ($FULFLLD_REPO_ROOTS | str join ' or '); its tickets get no agent."
            return null
        }
        let earlier = $handed | where repo == $repo | get ticket
        let row = $doing | where {|r| $repo in ($repos | get $r.ticket) and $r.ticket not-in $earlier } | get -o 0
        if $row == null {
            fulbot-say $log $"($repo): every ticket for today was already handed over \(($earlier | str join ', ')\)."
            return null
        }
        {repo: $repo, path: $path, row: $row, earlier: $earlier, prompt: (fulbot-agent-prompt $repo $row $repos)}
    } | compact
    if ($handoffs | is-empty) { return }
    for h in $handoffs {
        let before = if ($h.earlier | is-empty) { "" } else { $" \(handed earlier today: ($h.earlier | str join ', ')\)" }
        fulbot-say $log $"($h.repo): ($h.row.ticket), ($h.row.today)($before)"
    }
    if not (do $ask $"Hand today's work to agents in ($handoffs | length) repositor(if ($handoffs | length) == 1 { 'y' } else { 'ies' })?") { return }
    for h in $handoffs {
        let got = (sidekick-hand-off $h.path $h.prompt)
        do $record_agent {
            kind: agent
            repo: $h.repo
            cwd: $h.path
            session: $got.session
            started: $got.started
            session_id: $got.session_id
            tickets: [$h.row.ticket]
            prompt: $h.prompt
            at: (date now)
        }
        let now_handed = if ($handed_file | path exists) { ^cat $handed_file | from json } else { [] }
        $now_handed | append {
            ticket: $h.row.ticket
            title: $h.row.title
            repo: $h.repo
            today: $h.row.today
            pr_date: $h.row.pr_date
            session: $got.session
            at: (date now)
        } | to json | save -f $handed_file
        if $got.started {
            fulbot-say $log $"($h.repo): started agent session '($got.session)' on ($h.row.ticket); <leader>aa in ($h.path) opens it."
        } else {
            fulbot-say -e $log $"[WARN] ($h.repo): typed ($h.row.ticket)'s prompt into the running session '($got.session)' without sending it; read it and submit it there yourself."
        }
    }
}

# How far today must get a ticket whose PR is due tomorrow for `fulbot today` to have it finished and committed today
# instead, rather than leave a small remainder to finish tomorrow; its PR still opens tomorrow.
const FINISH_TODAY_FROM = 75

# `fulbot today`'s plan for `work` (rows of key, summary, points, progress, full_days, remaining, uuid, in rank order)
# over the working `days` left: the total remaining work spread evenly over them, each ticket's PR date the day that
# pace finishes it, and today's action (finish + PR, finish + commit, reach N%, or none). With no days left everything
# is due `today`.
def sprint-schedule [work: list, days: list, today: datetime] {
    let pace = ($work | get -o remaining | append 0 | math sum) / ([($days | length) 1] | math max)
    mut plan = []
    mut done_by = 0.0
    for w in $work {
        let start = $done_by
        $done_by = $done_by + $w.remaining
        # The day the running total is done by; the small margin keeps a total that lands exactly on a day's end there.
        let day_index = if $pace == 0 { 0 } else { [((($done_by / $pace) - 0.000001 | math ceil) - 1) 0] | math max }
        let pr_date = $days | get -o $day_index | default ($days | last | default $today)
        let action = if $day_index == 0 {
            "finish + PR"
        } else if $start < $pace {
            let reach = $w.progress + ($pace - $start) / $w.full_days * 100 | math round
            if $day_index == 1 and $reach >= $FINISH_TODAY_FROM { "finish + commit" } else { $"reach ($reach)%" }
        } else { "" }
        $plan = ($plan | append {
            ticket: $w.key
            summary: ($w.summary | str substring 0..40)
            title: $w.summary
            points: $w.points
            done: $"($w.progress)%"
            remaining_d: ($w.remaining | math round -p 1)
            today: $action
            pr_date: ($pr_date | format date "%a %d %b")
            uuid: $w.uuid
            # The end of the PR date: a bare date is that day's midnight in Taskwarrior.
            due: ($pr_date | format date "%Y-%m-%dT23:59:59")
        })
    }
    $plan
}

alias mt = meghnaad
