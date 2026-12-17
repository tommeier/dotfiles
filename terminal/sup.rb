# frozen_string_literal: true

require 'open3'
require 'optparse'
require 'set'

# Both shells call this from startup(). Keep all decisions in one place so the
# preview and the real run use the same refs, paths and protection rules.
class Sup
  class Error < StandardError; end

  PROTECTED = %w[main master dev development staging production].freeze
  OPERATIONS = %w[MERGE_HEAD rebase-merge rebase-apply CHERRY_PICK_HEAD REVERT_HEAD
                  BISECT_START sequencer index.lock].freeze

  def initialize(preview:, audit:, remote:, window:)
    @preview, @audit, @remote, @window = preview, audit, remote, window
    @removed = @deleted = @kept = 0
  end

  def git(*args)
    output, error, result = Open3.capture3('git', *args)
    raise Error, "#{args.first} failed. #{error.strip}" unless result.success?

    output
  end

  def run
    @root = git('rev-parse', '--show-toplevel').chomp
    puts "==> #{@root}"
    if @preview
      puts '==> Preview using local remote-tracking refs (no fetch)'
    else
      git('remote').lines(chomp: true).each do |remote|
        puts "==> Fetching and pruning #{remote}"
        git('fetch', '--prune', '--tags', remote)
      end
      git('worktree', 'prune')
    end

    @origin = git('symbolic-ref', 'refs/remotes/origin/HEAD').chomp
    raise Error, 'Missing origin default branch' unless @origin.start_with?('refs/remotes/origin/')

    @default = @origin.delete_prefix('refs/remotes/origin/')
    @target = git('rev-parse', '--verify', "#{@origin}^{commit}").chomp
    @heads = refs('refs/heads')
    @trees = worktrees
    @rebasing = @trees.map { |tree| rebase_branch(tree) }.compact
    report_inventory if @audit
    switch_and_update
    @published = refs('refs/remotes')
    remove_remote_branches if @remote
    clean_local
    unless @preview
      home = @trees.find { |t| t['branch'] == @default }
      if home && File.file?(File.join(home['worktree'], '.gitmodules')) && !blocker(home)
        git('-C', home['worktree'], 'submodule', 'update', '--init')
      end
      git('gc', '--auto')
    end
    puts "==> #{@preview ? 'Would remove' : 'Removed'} #{@removed} worktree(s), " \
         "#{@deleted} branch(es). Kept #{@kept} for review."
    @destination
  end

  def refs(prefix, *options)
    git('for-each-ref', *options, '--format=%(refname) %(objectname) %(symref)', prefix)
      .lines.map { |line| line.split }.reject { |_, _, link| link }
      .to_h.transform_keys { |ref| ref.delete_prefix("#{prefix}/") }
  end

  def worktrees(root = '.')
    git('-C', root, 'worktree', 'list', '--porcelain', '-z').split("\0\0").map do |record|
      tree = record.split("\0").to_h { |field| key, _, value = field.partition(' '); [key, value] }
      tree['branch'] = tree['branch']&.delete_prefix('refs/heads/')
      tree
    end
  end

  def blocker(tree)
    path = tree.fetch('worktree')
    return 'locked' if tree.key?('locked')
    return 'missing' if tree.key?('prunable') || !File.exist?(File.join(path, '.git'))

    dir = git('-C', path, 'rev-parse', '--absolute-git-dir').chomp
    operation = OPERATIONS.find { |name| File.exist?(File.join(dir, name)) }
    untracked = @audit ? 'all' : 'normal'
    changes = git('-C', path, 'status', '--porcelain', "--untracked-files=#{untracked}",
                  '--ignore-submodules=none').lines(chomp: true)
    reasons = []
    reasons << "in progress #{operation}" if operation
    unless changes.empty?
      sample = changes.take(@audit ? 12 : 3)
      more = changes.size - sample.size
      reasons << "dirty #{sample.join(@audit ? "\n      " : ', ')}#{more.positive? ? " (+#{more} more)" : ''}"
    end
    reasons.join(', ') unless reasons.empty?
  rescue Error => e
    "inaccessible (#{e.message})"
  end

  def rebase_branch(tree)
    return unless tree.key?('detached') && !tree.key?('prunable') && !tree.key?('locked')

    dir = git('-C', tree['worktree'], 'rev-parse', '--absolute-git-dir').chomp
    %w[rebase-merge rebase-apply].each do |mode|
      file = File.join(dir, mode, 'head-name')
      return File.read(file).chomp.delete_prefix('refs/heads/') if File.file?(file)
    end
    nil
  end

  def switch_and_update
    current = @trees.find { |t| t['worktree'] == @root }
    home = @trees.find { |t| t['branch'] == @default }
    local = @heads[@default]
    if local && local != @target && !system('git', 'merge-base', '--is-ancestor', local, @target)
      raise Error, "Local #{@default} is ahead of or diverged from origin. Leaving it and all branches alone."
    end

    if local != @target
      reason = home && blocker(home)
      raise Error, "Cannot update #{@default} in #{home['worktree']} (#{reason})" if reason

      # During a rebase, HEAD is detached even though a branch is in use.
      if @rebasing.include?(@default)
        raise Error, "#{@default} is being rebased"
      end
      puts "==> #{@preview ? 'Would update' : 'Updating'} #{@default} to #{@target[0, 10]}"
      unless @preview
        if home
          puts git('-C', home['worktree'], 'merge', '--ff-only', '--no-autostash', '--no-overwrite-ignore', @target)
        elsif local
          git('update-ref', '-m', 'sup: fast-forward', "refs/heads/#{@default}", @target, local)
        else
          git('branch', '--track', @default, @origin)
        end
      end
      @heads[@default] = @target
    end

    return unless current && current['branch'] && current != home && !blocker(current)

    if home
      return if home.key?('locked') || home.key?('prunable')

      puts "==> #{@preview ? 'Would switch' : 'Switching'} to #{home['worktree']}"
      @destination = home['worktree'] unless @preview
    else
      puts "==> #{@preview ? 'Would switch' : 'Switching'} to #{@default}"
      git('switch', '--no-guess', '--no-overwrite-ignore', @default) unless @preview
      current['branch'] = @default
      current['HEAD'] = @target
    end
  end

  def protected?(branch)
    branch == @default || PROTECTED.include?(branch)
  end

  def report_inventory
    puts '==> Stashes and shared local tips (review only)'
    print git('stash', 'list', '--format=  %gd %h %cr %gs')
    @heads.group_by { |_, sha| sha }.each do |sha, entries|
      puts "  #{sha[0, 10]}  #{entries.map(&:first).join(', ')}" if entries.size > 1
    end
  end

  def keep(label, reason)
    puts "  - [kept] #{label} (#{reason})"
    @kept += 1
  end

  def clean_local
    puts "==> Checking local work against origin/#{@default} (#{@target[0, 10]})"
    merged = refs('refs/heads', "--merged=#{@target}")
    live = @published.keys.map { |name| name.partition('/').last }.to_set
    occupied = @trees.group_by { |t| t['branch'] }

    @trees.each do |tree|
      name = tree['branch']
      next if name && !protected?(name) && @heads.key?(name)

      reason = blocker(tree)
      if name
        keep("#{tree['worktree']} (#{name})", reason) if reason
      else
        keep(tree['worktree'], ["detached #{tree['HEAD'][0, 10]}", reason].compact.join(', '))
      end
    end

    @heads.each do |name, sha|
      next if protected?(name)

      trees = occupied.fetch(name, [])
      tree = trees.first
      label = tree ? "#{tree['worktree']} (#{name})" : name
      reason = tree && blocker(tree)
      reason ||= 'tip changed' if tree && tree['HEAD'] != sha
      if reason
        keep(label, reason)
        next
      end

      kind = merged[name] == sha ? 'ancestor' : nil
      kind ||= 'squash' if !live.include?(name) && squash?(sha, tree)
      unless kind
        keep(label, 'unmerged') if @audit && tree
        next
      end
      if live.include?(name)
        keep(label, 'still on remote')
      elsif trees.size > 1 || (tree && [@root, @trees.first['worktree']].include?(tree['worktree']))
        keep(label, 'occupied')
      elsif just_created?(name)
        keep(label, 'new branch without commits')
      elsif @rebasing.include?(name)
        keep(label, 'rebase in progress')
      else
        remove(name, sha, tree, label, kind)
      end
    end
  end

  # A fresh worktree starts at a merged commit, often origin/main itself.
  def just_created?(name)
    log = git('reflog', 'show', '-2', '--date=unix', '--format=%gD %gs', "refs/heads/#{name}").lines
    log.size == 1 && log.first.include?('branch: Created from ') &&
      log.first[/@\{(\d+)\}/, 1].to_i > Time.now.to_i - 86_400
  end

  REBAR_CACHE = %r{\A!! _build/[^/]+/lib/\.rebar3/rebar_compiler_erl/source\.dag\z}.freeze

  # Read the enclosing checkout's committed lock without evaluating project code.
  def mix_pin(tree, relative)
    project = File.dirname(File.dirname(relative))
    name = Regexp.escape(File.basename(relative))
    parent = ['-C', tree['worktree']]
    git(*parent, 'check-ignore', '--quiet', '--', relative)
    git(*parent, 'cat-file', '-e', "#{tree['HEAD']}:#{project}/mix.exs")
    lock = git(*parent, 'cat-file', 'blob', "#{tree['HEAD']}:#{project}/mix.lock")
    entries = lock.lines.grep(/^\s*"#{name}":/)
    return unless entries.one?

    entries.first.match(/^\s*"#{name}":\s*\{:git,\s*"([^"\\]+)",\s*"([0-9a-f]{40}|[0-9a-f]{64})",\s*\[.*\]\},?\s*$/)&.captures
  end

  def nested_blocker(tree, relative)
    root = File.join(tree['worktree'], relative)
    marker = File.join(root, '.git')
    return 'not a Mix dependency' unless File.basename(File.dirname(root)) == 'deps'
    return 'linked checkout' unless File.directory?(marker) && !File.symlink?(marker)

    source, commit = mix_pin(tree, relative)
    return 'missing Git pin' unless commit

    dep = ['-C', root]
    # Compare the configured URL before Git applies local insteadOf rewrites.
    urls = git(*dep, 'config', '--local', '--get-all', 'remote.origin.url').lines(chomp: true)
    return 'source mismatch' unless urls == [source]

    trees = worktrees(root)
    return 'linked worktree' unless trees.one? && trees.first['worktree'] == root
    return 'attached branch' unless trees.first.key?('detached')
    return 'commit mismatch' unless trees.first['HEAD'] == commit

    operation = OPERATIONS.find { |name| File.exist?(File.join(marker, name)) }
    return operation if operation

    refs = git(*dep, 'for-each-ref', '--format=%(refname)').lines
    return 'local refs or stashes' unless refs.all? { |ref| ref.start_with?('refs/remotes/origin/') }
    unpublished = git(*dep, 'rev-list', '-1', 'HEAD', '--not', '--remotes=origin')
    return 'commit absent from origin refs' unless unpublished.empty?

    index = git(*dep, 'ls-files', '-v', '-z').split("\0")
    return 'hidden index entries' unless index.all? { |file| file.start_with?('H ') }

    # Even ignored files may contain local work. Rebar's compiler graph is rebuildable.
    files = git(*dep, '-c', 'core.fsmonitor=false', '-c', 'core.untrackedCache=false',
                'status', '--porcelain=v1', '-z', '--ignored=traditional', '--untracked-files=all',
                '--ignore-submodules=none').split("\0")
    return 'local files' unless files.all? { |file| REBAR_CACHE.match?(file) }

    # A detached commit may now be reachable only through a reflog.
    return 'unreachable Git objects' unless git(*dep, 'fsck', '--no-progress', '--no-reflogs', '--unreachable').empty?

    nil
  rescue Error, SystemCallError, ArgumentError
    'could not verify dependency'
  end

  def remove(name, sha, tree, label, kind)
    if tree
      path = tree['worktree']
      # Check every marker, including repositories inside ignored directories.
      nested, result = Open3.capture2('find', path, '-mindepth', '2', '-name', '.git', '-print0')
      return keep(label, 'could not inspect directory') unless result.success?

      nested.split("\0").each do |marker|
        relative = File.dirname(marker).delete_prefix("#{path}/")
        reason = nested_blocker(tree, relative)
        return keep(label, "contains another checkout at #{relative} (#{reason})") if reason

        kind = "#{kind}, pinned Mix dependency #{relative}"
      end
      unless @preview
        raise Error, "Worktree changed at #{path}" unless worktrees.include?(tree) && !blocker(tree)

        git('worktree', 'remove', '--', path)
      end
      @removed += 1
    end
    unless @preview
      # Let git branch enforce checkout/rebase protection and clean up config.
      raise Error, "Branch #{name} moved" unless git('rev-parse', '--verify', "refs/heads/#{name}").chomp == sha

      git('branch', '-D', '--', name)
    end
    @deleted += 1
    puts "  x [#{@preview ? 'would delete' : 'deleted'}] #{label} (#{kind})"
  end

  # A squash must change exactly the same paths, file modes and before/after
  # blobs as one upstream commit. Raw diffs avoid reading every file's content
  # or treating whitespace-only differences as equal.
  RAW_DIFF = %w[--raw --no-abbrev --no-renames --no-relative --ignore-submodules=none].freeze

  def index_squashes
    @changes = Set.new
    history = git('log', '--format=tformat:%ct', '--no-merges', '-n', @window.to_s, *RAW_DIFF, @target)
    dates = history.lines.slice_before(/^\d/).map do |commit|
      @changes << commit.drop(2).join
      commit.first.to_i
    end
    # Thousands of old local snapshots can make per-branch history walks
    # expensive. Always check linked worktrees, even outside the window.
    return if dates.size < @window

    @recent = git('rev-list', '--no-walk', '--branches', "--max-age=#{dates.min}").lines(chomp: true).to_set
  end

  def squash?(sha, tree)
    return false if @window.zero?

    index_squashes unless @changes
    return false if !tree && @recent && !@recent.include?(sha)

    delta, _, result = Open3.capture3('git', 'diff', *RAW_DIFF, '--merge-base', @target, sha)
    return false unless result.success? && !delta.empty? && @changes.include?(delta)

    # Keep the branch if main has since reverted or edited any of these files.
    files = %w[--no-renames --no-relative --name-only -z --ignore-submodules=none]
    changed = git('diff', *files, '--merge-base', @target, sha).split("\0")
    (changed & git('diff', *files, @target, sha).split("\0")).empty?
  end

  def remove_remote_branches
    candidates = refs('refs/remotes/origin', "--merged=#{@target}")
    occupied = @trees.map { |tree| tree['branch'] } + @rebasing
    candidates.reject! { |name, _| protected?(name) || occupied.include?(name) }
    return if candidates.empty?

    urls = git('remote', 'get-url', '--push', '--all', 'origin').lines(chomp: true)
    repo = urls.first&.match(%r{\A(?:git@github\.com:|https://github\.com/)([\w.-]+/[\w.-]+?)(?:\.git)?\z})
    raise Error, 'remote_sup requires one GitHub origin' unless urls == [git('remote', 'get-url', 'origin').chomp] && repo

    default, result = Open3.capture2('gh', 'api', '--hostname', 'github.com',
                                    "repos/#{repo[1]}", '--jq', '.default_branch')
    raise Error, 'Cannot verify the GitHub default branch' unless result.success? && default.chomp == @default

    prs, result = Open3.capture2('gh', 'api', '--hostname', 'github.com', '--paginate',
                               "repos/#{repo[1]}/pulls?state=open&per_page=100",
                               '--jq', '.[] | .head.ref, .base.ref')
    raise Error, 'Could not check open PRs. Skipping remote deletion.' unless result.success?

    prs.lines(chomp: true).each { |name| candidates.delete(name) }
    return if candidates.empty?

    puts "==> #{@preview ? 'Would delete' : 'Deleting'} from origin: #{candidates.keys.join(', ')}"
    leases = candidates.map { |name, sha| "--force-with-lease=refs/heads/#{name}:#{sha}" }
    deletes = candidates.keys.map { |name| ":refs/heads/#{name}" }
    git('push', '--atomic', '--no-follow-tags', *leases, 'origin', *deletes) unless @preview
    candidates.each_key { |name| @published.delete("origin/#{name}") }
  end
end

remote = ARGV.first == 'remove_remote_branches'
ARGV.shift if remote
preview = !ENV['SUP_DRY_RUN'].to_s.empty? || (remote && !ENV['DEBUG'].to_s.empty?)
audit = false
options = OptionParser.new do |opts|
  opts.banner = 'Usage: sup [--dry-run | --audit [REPO ...]] or remote_sup [--dry-run]'
  opts.on('-n', '--dry-run', 'Preview using already fetched refs') { preview = true }
  opts.on('--audit', 'Preview and list worktrees, stashes and duplicate branch tips') { audit = preview = true }
  opts.on('-h', '--help', 'Show this help') { puts opts; exit }
end
begin
  options.parse!
  raise OptionParser::InvalidArgument, 'Only sup --audit takes paths' unless ARGV.empty? || (audit && !remote)
  window = ENV.fetch('SUP_PATCH_ID_WINDOW', '500')
  raise OptionParser::InvalidArgument, 'Invalid SUP_PATCH_ID_WINDOW' unless window.match?(/\A\d+\z/)
rescue OptionParser::ParseError => e
  abort "#{e.message}\n#{options}"
end

ENV['GIT_OPTIONAL_LOCKS'] = '0'
ENV['GIT_NO_LAZY_FETCH'] = '1' if preview
failed = false
(ARGV.empty? ? ['.'] : ARGV).each do |dir|
  Dir.chdir(dir) do
    destination = Sup.new(preview: preview, audit: audit, remote: remote, window: window.to_i).run
    IO.new(3).write(destination) if destination
  end
rescue Sup::Error, SystemCallError => e
  warn "sup (#{dir}) stopped. #{e.message}"
  failed = true
end
exit 1 if failed
