# 70-functions.zsh
# Utility functions for common tasks

# =============================================================================
# Port Check
# =============================================================================

# Check if a port is in use
# Usage: portcheck 8080
portcheck() {
    sudo nc localhost $1 < /dev/null; echo $?
}

# =============================================================================
# Git Update Workflow
# =============================================================================

# Stash changes, update master, return to branch, and pop stash
# Usage: ggupdate
ggupdate() {
  local branch=$(git rev-parse --abbrev-ref HEAD)
  git checkout main &&
  git pull &&
  git checkout "$branch" &&
  git rebase main
}

# =============================================================================
# Azure Kubernetes Service (AKS) Credential Management
# =============================================================================

# Refresh AKS credentials (force overwrite)
# Usage: aks-refresh-creds <cluster-name> <resource-group>
aks-refresh-creds() {
  az aks get-credentials \
    --name "$1" \
    --resource-group "$2" \
    --overwrite-existing
}

# Ensure AKS credentials exist (fetch if missing)
# Usage: aks-ensure-creds <cluster-name> <resource-group>
aks-ensure-creds() {
  local cluster_name="$1"
  local resource_group="$2"

  if kubectl config get-contexts "$cluster_name" >/dev/null 2>&1; then
    return 0
  fi

  echo "🔐 Fetching AKS credentials for $cluster_name..."
  az aks get-credentials \
    --name "$cluster_name" \
    --resource-group "$resource_group" \
    --overwrite-existing

  kubectl config use-context "$cluster_name" >/dev/null 2>&1
}


# Install project dependencies in a directory, detecting the package manager.
# Node priority: pnpm > bun > yarn > npm (lockfile first, then packageManager
# field in package.json, then npm as default). Maven if pom.xml exists.
# Go (go mod download) if go.mod exists.
# Usage: _install_worktree_deps <abs-path>
_install_worktree_deps() {
  local dir="$1"
  local tool=""

  if [[ -f "${dir}/package.json" ]]; then
    if [[ -f "${dir}/pnpm-lock.yaml" ]]; then
      tool="pnpm"
    elif [[ -f "${dir}/bun.lockb" || -f "${dir}/bun.lock" ]]; then
      tool="bun"
    elif [[ -f "${dir}/yarn.lock" ]]; then
      tool="yarn"
    elif [[ -f "${dir}/package-lock.json" ]]; then
      tool="npm"
    elif grep -Eq '"packageManager"[[:space:]]*:[[:space:]]*"pnpm@' "${dir}/package.json"; then
      tool="pnpm"
    elif grep -Eq '"packageManager"[[:space:]]*:[[:space:]]*"yarn@' "${dir}/package.json"; then
      tool="yarn"
    elif grep -Eq '"packageManager"[[:space:]]*:[[:space:]]*"bun@' "${dir}/package.json"; then
      tool="bun"
    else
      tool="npm"
    fi
  elif [[ -f "${dir}/pom.xml" ]]; then
    tool="mvn"
  elif [[ -f "${dir}/go.mod" ]]; then
    echo "📦 Running go mod download..."
    if ! command -v go >/dev/null 2>&1; then
      echo "❌ go not found; install it first"
      return 1
    fi
    if (cd "$dir" && go mod download); then
      echo "✅ go mod download completed"
      return 0
    else
      echo "❌ go mod download failed"
      return 1
    fi
  else
    return 0
  fi

  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "❌ $tool not found; install it first (for pnpm/yarn, try: corepack enable)"
    return 1
  fi

  echo "📦 Running $tool install..."
  if (cd "$dir" && "$tool" install); then
    echo "✅ $tool install completed"
  else
    echo "❌ $tool install failed"
    return 1
  fi

  # Husky: hooksPath is shared across worktrees via the bare repo config,
  # but .husky/_ is generated per worktree. Ensure it exists.
  if [[ -d "${dir}/.husky" && ! -d "${dir}/.husky/_" ]]; then
    echo "🪝 Setting up husky hooks..."
    (cd "$dir" && npx --no-install husky install 2>/dev/null || npx --no-install husky)
  fi
}


create_worktree() {
  local issue_key="$1"
  local base_branch="$2"

  # Allow either "dev" or "origin/dev"
  base_branch="${base_branch#origin/}"

  if [[ -z "$issue_key" || -z "$base_branch" ]]; then
    echo "❌ Usage: create_worktree <ISSUE-KEY> <base-branch>"
    return 1
  fi

  # git-common-dir resolves to the bare repo's .git dir, regardless of which
  # worktree (main, dev, other-issue, ...) you're currently in.
  local git_common_dir
  git_common_dir=$(git rev-parse --git-common-dir 2>/dev/null)
  [[ -z "$git_common_dir" ]] && echo "❌ Not in a git repository" && return 1

  local container
  container=$(cd "$(dirname "$git_common_dir")" && pwd)

  local repo_name
  repo_name=$(basename "$container")

  local worktree_path="${container}/${issue_key}"
  if [[ -e "$worktree_path" ]]; then
    echo "❌ Worktree path already exists: $worktree_path"
    return 1
  fi

  echo "📦 Repository: $repo_name"
  echo "🎫 Issue:      $issue_key"
  echo "🌿 Base:       $base_branch"
  echo ""

  echo "🔄 Fetching latest refs from origin..."
  if ! git --git-dir="$git_common_dir" fetch --prune origin; then
    echo "❌ Failed to fetch refs from origin"
    return 1
  fi

  local start_point=""

  if git --git-dir="$git_common_dir" show-ref --verify --quiet "refs/remotes/origin/${base_branch}"; then
    start_point="origin/${base_branch}"
    echo "✅ Using latest remote base: ${start_point}"
  elif git --git-dir="$git_common_dir" show-ref --verify --quiet "refs/heads/${base_branch}"; then
    start_point="${base_branch}"
    echo "⚠️  Remote base not found; falling back to local branch: ${start_point}"
  else
    echo "❌ Base branch '${base_branch}' not found locally or on origin"
    echo "💡 Check available branches with: git branch -a"
    return 1
  fi

  echo ""
  echo "🔨 Creating worktree: $issue_key"
  if ! git --git-dir="$git_common_dir" worktree add -b "$issue_key" "$worktree_path" "$start_point"; then
    echo "❌ Failed to create worktree"
    return 1
  fi

  local abs_worktree_path
  abs_worktree_path=$(cd "$worktree_path" && pwd)
  echo "✅ Worktree created!"
  echo "📍 Path: $abs_worktree_path"
  echo ""

  _install_worktree_deps "$abs_worktree_path"

  echo ""
  echo "📂 Switching to worktree..."
  cd "$abs_worktree_path" || return 1
  echo "✅ Done! Now in: $(pwd)"
}


checkout_worktree() {
  local branch="$1"

  # Allow either "dev" or "origin/dev"
  branch="${branch#origin/}"

  if [[ -z "$branch" ]]; then
    echo "❌ Usage: checkout_worktree <branch-name>"
    return 1
  fi

  # git-common-dir resolves to the bare repo's .git dir, regardless of which
  # worktree (main, dev, other-issue, ...) you're currently in.
  local git_common_dir
  git_common_dir=$(git rev-parse --git-common-dir 2>/dev/null)
  [[ -z "$git_common_dir" ]] && echo "❌ Not in a git repository" && return 1

  local container
  container=$(cd "$(dirname "$git_common_dir")" && pwd)

  local repo_name
  repo_name=$(basename "$container")

  # Use only the last path component of the branch name as folder name
  local folder_name="${branch##*/}"
  local worktree_path="${container}/${folder_name}"
  if [[ -e "$worktree_path" ]]; then
    echo "❌ Worktree path already exists: $worktree_path"
    return 1
  fi

  echo "📦 Repository: $repo_name"
  echo "🌿 Branch:     $branch"
  echo "📍 Folder:     $folder_name"
  echo ""

  echo "🔄 Fetching latest refs from origin..."
  if ! git --git-dir="$git_common_dir" fetch --prune origin; then
    echo "❌ Failed to fetch refs from origin"
    return 1
  fi

  local has_local_branch=0
  local has_remote_branch=0

  if git --git-dir="$git_common_dir" show-ref --verify --quiet "refs/heads/${branch}"; then
    has_local_branch=1
  fi

  if git --git-dir="$git_common_dir" show-ref --verify --quiet "refs/remotes/origin/${branch}"; then
    has_remote_branch=1
  fi

  if [[ "$has_local_branch" -eq 0 && "$has_remote_branch" -eq 0 ]]; then
    echo "❌ Branch '${branch}' not found locally or on origin"
    echo "💡 Check available remote branches with: git branch -r"
    return 1
  fi

  echo ""
  echo "🔨 Creating worktree: $folder_name"
  # If a local branch with this name already exists, just check it out;
  # otherwise create a local tracking branch from origin/<branch>.
  if [[ "$has_local_branch" -eq 1 ]]; then
    if ! git --git-dir="$git_common_dir" worktree add "$worktree_path" "$branch"; then
      echo "❌ Failed to create worktree"
      return 1
    fi
  else
    if ! git --git-dir="$git_common_dir" worktree add -b "$branch" "$worktree_path" "origin/${branch}"; then
      echo "❌ Failed to create worktree"
      return 1
    fi
  fi

  local abs_worktree_path
  abs_worktree_path=$(cd "$worktree_path" && pwd)
  echo "✅ Worktree created!"
  echo "📍 Path: $abs_worktree_path"
  echo ""

  _install_worktree_deps "$abs_worktree_path"

  echo ""
  echo "📂 Switching to worktree..."
  cd "$abs_worktree_path" || return 1
  echo "✅ Done! Now in: $(pwd)"
}


close_worktree() {
  local branch="$1"

  if [[ -z "$branch" ]]; then
    echo "❌ Usage: close_worktree <branch-name>"
    return 1
  fi

  # git-common-dir resolves to the bare repo's .git dir, regardless of which
  # worktree (main, dev, other-issue, ...) you're currently in.
  local git_common_dir
  git_common_dir=$(git rev-parse --git-common-dir 2>/dev/null)
  [[ -z "$git_common_dir" ]] && echo "❌ Not in a git repository" && return 1

  local container
  container=$(cd "$(dirname "$git_common_dir")" && pwd)

  local folder_name="${branch##*/}"
  local worktree_path="${container}/${folder_name}"

  if [[ ! -d "$worktree_path" ]]; then
    echo "❌ Worktree path does not exist: $worktree_path"
    return 1
  fi

  # If we're currently inside the worktree being removed, step out first
  local current_dir
  current_dir=$(pwd)
  if [[ "$current_dir" == "$worktree_path"* ]]; then
    cd "$container" || return 1
  fi

  echo "🗑️  Removing worktree: $worktree_path"
  if ! git --git-dir="$git_common_dir" worktree remove --force "$worktree_path"; then
    echo "❌ Failed to remove worktree"
    return 1
  fi

  echo "🗑️  Deleting local branch: $branch"
  if ! git --git-dir="$git_common_dir" branch -D "$branch" 2>/dev/null; then
    echo "⚠️  Local branch not found or already deleted: $branch"
  fi

  echo "🧹 Pruning stale worktree metadata..."
  git --git-dir="$git_common_dir" worktree prune

  echo "✅ Done!"
}


alias gwtc='create_worktree'
alias gwtck='checkout_worktree'
alias gwtcl='close_worktree'

alias tmux-save='tmux list-sessions -F "#{session_name}" > ~/.tmux_sessions_last.txt'
