# frozen_string_literal: true

require 'open3'
require 'optparse'
require 'set'
require_relative 'worktree_checks'

# Both shells call this from startup(). Keep all decisions in one place so the
# preview and the real run use the same refs, paths and protection rules.
class Sup
  include WorktreeChecks

  DECORATE = $stdout.tty? && ENV['TERM'] != 'dumb' && ENV['NO_COLOR'].to_s.empty?
  PROTECTED = %w[main master dev development staging production].freeze

  attr_reader :removed, :deleted, :remote_deleted, :kept, :dirty, :stashes, :shared

  def self.style(text, colour)
    DECORATE ? "\e[#{colour}m#{text}\e[0m" : text
  end

  def self.count(n, noun, plural = "#{noun}s")
    "#{n} #{n == 1 ? noun : plural}"
  end

  def self.summary(repos, preview, started)
    removed = repos.sum(&:removed)
    deleted = repos.sum(&:deleted)
    remote = repos.sum(&:remote_deleted)
    if removed + deleted + remote == 0
      action = 'Nothing to remove'
    else
      counts = [count(removed, 'worktree'), count(deleted, 'branch', 'branches')]
      counts << count(remote, 'remote branch', 'remote branches') if remote.positive?
      action = "#{preview ? 'Would remove' : 'Removed'} #{counts.join(', ')}"
    end
    icon = DECORATE ? (preview ? '◆ ' : '✓ ') : ''
    parts = [style("#{icon}#{action}", preview ? '1;36' : '1;32')]
    kept = repos.sum(&:kept)
    dirty = repos.sum(&:dirty)
    if kept.positive?
      detail = dirty.positive? ? style(" (#{dirty} dirty)", 33) : ''
      parts << "#{kept} kept#{detail}"
    end
    if repos.size > 1
      parts << count(repos.sum(&:stashes), 'stash', 'stashes')
      parts << count(repos.sum(&:shared), 'shared tip')
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    "#{parts.join(' · ')}  #{style(format('%.1fs', elapsed), 2)}"
  end

  def initialize(preview:, audit:, remote:, window:)
    @preview, @audit, @remote, @window = preview, audit, remote, window
    @removed = @deleted = @remote_deleted = @kept = @dirty = @stashes = @shared = 0
  end

  def display_path(path, relative: true)
    return path unless DECORATE
    return '.' if relative && path == @root
    return "./#{path.delete_prefix(@root + '/')}" if relative && path.start_with?(@root + '/')

    path.sub(/\A#{Regexp.escape(Dir.home)}\//, '~/')
  end

  def tree_label(tree)
    path = display_path(tree.fetch('worktree'))
    return path unless tree['branch']

    "#{tree['branch']}  #{Sup.style(path, 2)}"
  end

  def phase(text)
    puts "  #{Sup.style('>', 36)} #{text}"
  end

  def header
    mode = @preview ? 'PREVIEW' : 'APPLY'
    mode = 'AUDIT' if @audit
    icon = DECORATE ? (@preview ? '🔎 ' : '🌳 ') : ''
    title = "#{icon}#{@remote ? 'remote_sup' : 'sup'}"
    badge = Sup.style(" #{mode} ", @preview ? '1;7;36' : '1;7;33')
    root = Sup.style(display_path(@root, relative: false), 1)
    puts "#{title} #{badge} #{root}#{@preview ? '  (local refs, no fetch)' : ''}"
  end

  def run
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @root = git('rev-parse', '--show-toplevel').chomp
    header
    unless @preview
      git('remote').lines(chomp: true).each do |remote|
        phase "Fetching and pruning #{remote}"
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
    puts "  #{Sup.summary([self], @preview, started)}"
    @destination
  end

  def refs(prefix, *options)
    git('for-each-ref', *options, '--format=%(refname) %(objectname) %(symref)', prefix)
      .lines.map { |line| line.split }.reject { |_, _, link| link }
      .to_h.transform_keys { |ref| ref.delete_prefix("#{prefix}/") }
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
      reasons << "dirty\n      #{sample.join("\n      ")}#{more.positive? ? " (+#{more} more)" : ''}"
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
      phase "#{@preview ? 'Would update' : 'Updating'} #{@default} to #{@target[0, 10]}"
      unless @preview
        if home
          options = %w[--ff-only --no-autostash --no-overwrite-ignore]
          options << '--no-stat' if DECORATE
          puts git('-C', home['worktree'], 'merge', *options, @target)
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

      phase "#{@preview ? 'Would switch' : 'Switching'} to #{display_path(home['worktree'])}"
      @destination = home['worktree'] unless @preview
    else
      phase "#{@preview ? 'Would switch' : 'Switching'} to #{@default}"
      git('switch', '--no-guess', '--no-overwrite-ignore', @default) unless @preview
      current['branch'] = @default
      current['HEAD'] = @target
    end
  end

  def protected?(branch)
    branch == @default || PROTECTED.include?(branch)
  end

  def report_inventory
    stashes = git('stash', 'list', '--format=    %gd %h %cr %gs').lines
    tips = @heads.group_by { |_, sha| sha }.select { |_, entries| entries.size > 1 }
    @stashes = stashes.size
    @shared = tips.size
    return if stashes.empty? && tips.empty?

    phase "#{Sup.count(@stashes, 'stash', 'stashes')} · #{Sup.count(@shared, 'shared tip')} (review only)"
    puts stashes
    tips.each { |sha, entries| puts "    #{sha[0, 10]}  #{entries.map(&:first).join(', ')}" }
  end

  def row(status, colour, label, detail)
    badge = Sup.style("[#{status}]".ljust(14), colour)
    puts "  #{badge} #{label}#{detail}"
  end

  def keep(label, reason)
    @dirty += 1 if reason.include?("dirty\n")
    case reason
    when 'unmerged', 'locked', 'occupied'
      row(reason, 2, label, '')
    when /\Adirty\n/
      row('dirty', 33, label, reason.delete_prefix('dirty'))
    else
      row('kept', 33, label, "  (#{reason})")
    end
    @kept += 1
  end

  def clean_local
    inventory = "#{Sup.count(@trees.size, 'worktree')} · #{Sup.count(@heads.size, 'branch', 'branches')}"
    phase "Checking #{inventory} against origin/#{@default} (#{@target[0, 10]})"
    # Bound concurrent Git reads and keep output in Git's order. Removal
    # still re-checks registration and status synchronously just before Git runs.
    blockers = @trees.each_slice(4).flat_map do |batch|
      jobs = batch.map { |tree| Thread.new { [tree.fetch('worktree'), blocker(tree)] } }
      jobs.map(&:value)
    end.to_h
    merged = refs('refs/heads', "--merged=#{@target}")
    live = @published.keys.map { |name| name.partition('/').last }.to_set
    occupied = @trees.group_by { |t| t['branch'] }

    @trees.each do |tree|
      name = tree['branch']
      next if name && !protected?(name) && @heads.key?(name)

      reason = blockers.fetch(tree['worktree'])
      if name
        keep(tree_label(tree), reason) if reason
      else
        keep(tree_label(tree), ["detached #{tree['HEAD'][0, 10]}", reason].compact.join(', '))
      end
    end

    @heads.each do |name, sha|
      next if protected?(name)

      trees = occupied.fetch(name, [])
      tree = trees.first
      label = tree ? tree_label(tree) : name
      reason = tree && blockers.fetch(tree['worktree'])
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

  def remove(name, sha, tree, label, kind)
    if tree
      path = tree['worktree']
      safe, detail = nested_checkouts(tree)
      return keep(label, detail) unless safe

      kind = "#{kind}, #{detail}" unless detail.empty?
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
    row(@preview ? 'would delete' : 'deleted', @preview ? 36 : 32, label, "  (#{kind})")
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

    phase "#{@preview ? 'Would delete' : 'Deleting'} from origin: #{candidates.keys.join(', ')}"
    leases = candidates.map { |name, sha| "--force-with-lease=refs/heads/#{name}:#{sha}" }
    deletes = candidates.keys.map { |name| ":refs/heads/#{name}" }
    git('push', '--atomic', '--no-follow-tags', *leases, 'origin', *deletes) unless @preview
    @remote_deleted = candidates.size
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
  opts.separator 'Terminal styles are automatic. Set NO_COLOR=1 for plain output.'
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
started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
dirs = ARGV.empty? ? ['.'] : ARGV
completed = []
dirs.each_with_index do |dir, index|
  puts if index.positive?
  Dir.chdir(dir) do
    repo = Sup.new(preview: preview, audit: audit, remote: remote, window: window.to_i)
    destination = repo.run
    IO.new(3).write(destination) if destination
    completed << repo
  end
rescue WorktreeChecks::Error, SystemCallError => e
  warn "sup (#{dir}) stopped. #{e.message}"
end
exit 1 unless completed.size == dirs.size

if dirs.size > 1
  puts "\n#{Sup.style("#{dirs.size} repositories", 1)}  #{Sup.summary(completed, preview, started)}"
end
