alias nuopen = open
alias open = ^open
alias neovide = ^open -a NeoVide.app
alias comm = cz c -a
alias neot = tmux split-window -bv -l 68% 'nvim ./'

alias ssscode = sss_code --fonts "Maple Mono=12" -n --radius 0 --padding-x 0 --padding-y 0

def "git syncus" [] {
    git switch main
    git pull
}

def cbr2cbz [arg] {
    let file_name = $arg | str replace cbr cbz
    let output = $"(pwd)/($file_name)"
    echo $output
    # unrar cbr to ./temp
    unrar x $arg ./temp/
    # zip ./temp to cbz
    cd ./temp
    ^zip -r $output ./* -x "*.DS_Store" -x "__MACOSX"
    # remove ./temp
    cd ../
    rm -rf ./temp
}

def tnvim [arg] {
    let p = $arg | path expand
    zellij action new-tab -l tnvim -c $p
}

const DOT_SUBMODULES = ["d_nvim" "d_claude"]

# Stage everything in the current repo, then commit and push if anything changed
def dot-commit-push [message: string] {
    git add .
    if (git status --porcelain | is-not-empty) {
        git commit -m $message
        git push
    }
}

# Stage the main repository's changes, turn each secret's value `dotr scan --fix` can template back into its variable
# tag (it prints each change and stages the fixed file again), and stop with an error if a secret is left that it
# couldn't fix, or the scan cannot finish.
# Submodule pointers stay unstaged: scan reads each staged path with `git show`, which fails on a submodule's entry.
# The submodules' own files are not scanned: dotr only runs where config.toml is.
def dot-scan-staged [] {
    git add --all
    git restore --staged ...($DOT_SUBMODULES | each {|sub| $"dotfiles/($sub)" })
    try { dotr scan --staged --fix } catch {
        error make --unspanned {
            msg: "dotcommit stopped: `dotr scan --staged --fix` found a secret it could not template, or could not finish. Nothing was committed or pushed."
        }
    }
}

# Scan the main repository for secrets (templating the ones it can), then commit with the arguments as the message in each submodule and push,
# then do the same in the main repository
def dotcommit [...msg] {
    let commit_message = $msg | str join " "
    print "Checking dotfiles for leaked secrets..."
    dot-scan-staged
    for sub in $DOT_SUBMODULES {
        print $"Committing in ($sub) submodule..."
        do {
            cd $"./dotfiles/($sub)/"
            if $sub == "d_nvim" {
                ./readme-gen.nu
                print "Generated README.md for nvim submodule"
            }
            dot-commit-push $commit_message
        }
    }
    print "Committing in dotfiles..."
    dot-commit-push $commit_message
}

def dotpull [] {
    git pull --recurse-submodules
    git submodule update --init
    for sub in $DOT_SUBMODULES {
        do {
            cd $"./dotfiles/($sub)/"
            git checkout main
            git pull
        }
    }
}

def "qn" [...inp] {
    let content = $"\n#### (date now | format date "%+")\n($inp | str join ' ')\n"
    run-external obsidian append path=Scratchpad/Jot.md content=($content)
}

def diff_from_now [dateinput] {
    let target_date = $dateinput | into datetime
    mut diff = $target_date - (date now) | into record | reject -o second millisecond microsecond | into duration | into string | split row " " | first
    # If diff ends with sec, then ignore it and return "0min"
    if $diff == null or $diff == "0sec" {
        echo "0min"
    } else {
        echo $diff
    }
}

# `bw login`, `bw unlock`, `bw lock` and `bw logout` pass every flag and argument through to bw and print what it
# prints. Bare, with nothing after them, they keep $env.BW_SESSION instead: login and unlock run with --raw and put
# the session key there, so later bw commands in this shell use it; lock and logout remove it.
def --env --wrapped "bw login" [...args] {
    if ($args | is-empty) { $env.BW_SESSION = (^bw login --raw) } else { ^bw login ...$args }
}

def --env --wrapped "bw unlock" [...args] {
    if ($args | is-empty) { $env.BW_SESSION = (^bw unlock --raw) } else { ^bw unlock ...$args }
}

def --env --wrapped "bw lock" [...args] {
    ^bw lock ...$args
    if ($args | is-empty) { hide-env -i BW_SESSION }
}

def --env --wrapped "bw logout" [...args] {
    ^bw logout ...$args
    if ($args | is-empty) { hide-env -i BW_SESSION }
}

# Converts WebM videos to MP4 for editing in DaVinci Resolve, which can't read VP8/VP9/AV1 video or Opus audio.
# Resolution is kept as it is. Video becomes H.264 at a visually lossless quality (--crf, lower is better and larger),
# 8-bit 4:2:0 so Resolve decodes it, at a constant frame rate: WebM screen and browser recordings are often variable,
# which Resolve drifts out of sync on. The rate is the source's own, or its average rounded when the stated one is a
# timebase like 1000. Audio becomes 256k AAC at 48 kHz. Each output goes next to its input with an .mp4 extension and
# is not overwritten unless --force.
# Usage: webm2mp4 clip.webm
#        webm2mp4 *.webm --crf 12 --force
#        ls *.webm | get name | webm2mp4
def webm2mp4 [...files: path, --crf: int = 14, --force(-f)] {
    let piped = $in
    let files = $files | append ($piped | default [])
    if ($files | is-empty) { error make {msg: "Give one or more .webm files, as arguments or piped in."} }
    for file in $files {
        let out = $file | path parse | update extension mp4 | path join
        if ($out | path exists) and not $force {
            print -e $"Skipping ($file): ($out) exists \(--force overwrites it\)."
            continue
        }
        let stream = (
            ^ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate,avg_frame_rate -of json $file
            | from json | get streams.0
        )
        let ratio = {|r| $r | split row "/" | into float | if ($in | length) == 2 and $in.1 != 0 { $in.0 / $in.1 } else { $in.0 } }
        let stated = do $ratio $stream.r_frame_rate
        let fps = if $stated > 0 and $stated <= 120 { $stream.r_frame_rate } else { do $ratio $stream.avg_frame_rate | math round | into string }
        print $"($file) -> ($out) \(($fps) fps\)"
        (^ffmpeg -hide_banner -loglevel error -stats (if $force { "-y" } else { "-n" }) -i $file
            -map 0:v:0 -map 0:a? -c:v libx264 -preset slow -crf $crf -pix_fmt yuv420p -fps_mode cfr -r $fps
            -c:a aac -b:a 256k -ar 48000 -movflags +faststart $out)
    }
}
