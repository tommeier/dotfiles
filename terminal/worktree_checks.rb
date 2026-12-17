# frozen_string_literal: true

require 'open3'

# Both cleanup commands decide which outer worktrees are eligible. This
# check only decides whether it is safe to remove their nested checkouts.
module WorktreeChecks
  extend self

  class Error < StandardError; end

  OPERATIONS = %w[MERGE_HEAD rebase-merge rebase-apply CHERRY_PICK_HEAD REVERT_HEAD
                  BISECT_START sequencer index.lock].freeze

  def git(*args)
    output, error, result = Open3.capture3('git', *args)
    raise Error, "#{args.first} failed. #{error.strip}" unless result.success?

    output
  end

  def worktrees(root = '.')
    git('-C', root, 'worktree', 'list', '--porcelain', '-z').split("\0\0").map do |record|
      tree = record.split("\0").to_h { |field| key, _, value = field.partition(' '); [key, value] }
      tree['branch'] = tree['branch']&.delete_prefix('refs/heads/')
      tree
    end
  end

  def nested_checkouts(tree)
    path = tree.fetch('worktree')
    nested, result = Open3.capture2('find', path, '-mindepth', '2', '-name', '.git', '-print0')
    return [false, 'could not inspect directory'] unless result.success?

    verified = nested.split("\0").map do |marker|
      relative = File.dirname(marker).delete_prefix("#{path}/")
      reason = nested_blocker(tree, relative)
      return [false, "contains another checkout at #{relative} (#{reason})"] if reason

      "pinned Mix dependency #{relative}"
    end
    [true, verified.join(', ')]
  rescue SystemCallError
    [false, 'could not inspect directory']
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
end

# clean-disk uses the exit status for the decision and stdout for the reason.
if $PROGRAM_NAME == __FILE__
  ENV['GIT_OPTIONAL_LOCKS'] = '0'
  ENV['GIT_NO_LAZY_FETCH'] = '1'
  tree = { 'worktree' => ARGV.fetch(0), 'HEAD' => ARGV.fetch(1) }
  safe, detail = WorktreeChecks.nested_checkouts(tree)
  puts detail
  exit safe
end
