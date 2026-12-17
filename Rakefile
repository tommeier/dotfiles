# frozen_string_literal: true

require 'cgi'
require 'erb'
require 'fileutils'
require 'json'
require 'rake'
require 'tempfile'
require 'tmpdir'

HOME = ENV.fetch('HOME')
ROOT = File.expand_path(__dir__)
DOTFILES = %w[
  zshrc zprofile bashrc bash_profile gitignore gitk irbrc pryrc psqlrc gemrc railsrc
  ackrc editorconfig terminal bin .tool-versions .ruby-version git-prompt-colors.sh
  claude/CLAUDE.md claude/statusline.sh p10k.zsh
].freeze

class Installer
  def initialize(preview: false)
    @preview = preview || ENV['DRY_RUN'] == 'true'
    @replace = ENV['REPLACE_ALL'] == 'true'
  end

  def install
    DOTFILES.each do |file|
      source = File.join(ROOT, file)
      next unless File.exist?(source)

      target = File.join(HOME, ".#{file.delete_prefix('.')}")
      next if File.identical?(source, target)

      change(target, 'link') { File.symlink(source, target) }
    end
    install_claude
    install_git
  end

  def install_git
    target = File.join(HOME, '.gitconfig')
    if !@replace && (File.exist?(target) || File.symlink?(target))
      puts "skip existing #{target}"
      return
    end
    # The template needs only the signing key. Never import the full shell environment.
    localrc = File.join(HOME, '.localrc')
    if File.file?(localrc)
      key = File.read(localrc)[/^export GPG_SIGNING_KEY=["']?([a-zA-Z0-9]+)["']?$/, 1]
      ENV['GPG_SIGNING_KEY'] = key if key
    end
    ensure_gpg_signing_key unless @preview
    template = File.read(File.join(ROOT, 'gitconfig.erb'))
    defaults = ERB.new(template).result(binding).strip
    marker = "# >>> dotfiles defaults >>>\n"
    finish = "\n# <<< dotfiles defaults <<<\n"
    existing = regular_contents(target)
    local = existing.to_s
    if local.start_with?(marker)
      abort 'Incomplete managed Git config block' unless local.include?(finish)
      local = local.partition(finish).last
    else
      # Older generated configs have no markers. Only the signing key may differ.
      previous = local[/^  signingkey = .*$/]
      legacy = previous ? defaults.sub(/^  signingkey = .*$/) { previous } : defaults
      if local == legacy || local.start_with?(legacy + "\n")
        local = local.delete_prefix(legacy).delete_prefix("\n")
      end
    end
    write(target, marker + defaults + finish + local)
  end

  private

  def regular_contents(target)
    File.read(target) if !File.symlink?(target) && File.file?(target)
  end

  def install_claude
    target = File.join(HOME, '.claude/settings.json')
    return if linked_parent?(target)

    defaults = JSON.parse(File.read(File.join(ROOT, 'claude/settings.json')))
    existing = regular_contents(target)
    if existing
      local = JSON.parse(existing)
      defaults.merge!(local)
      return if defaults == local
    end
    # Claude writes runtime settings here. A symlink would write into the public repo.
    write(target, JSON.pretty_generate(defaults) + "\n")
  end

  def write(target, body)
    return if regular_contents(target) == body

    change(target, 'generate') do
      Tempfile.create('dotfiles', File.dirname(target)) do |file|
        file.write(body)
        file.close
        File.rename(file.path, target)
      end
    end
  end

  def linked_parent?(target)
    parent = File.dirname(target)
    return false if parent == HOME || !File.symlink?(parent)

    puts "skip linked parent #{parent}"
    true
  end

  def change(target, action)
    return if linked_parent?(target)

    occupied = File.exist?(target) || File.symlink?(target)
    if occupied && !@replace
      puts "skip existing #{target}"
      return
    end
    puts "#{@preview ? 'would ' : ''}#{occupied ? 'back up and ' : ''}#{action} #{target}"
    return if @preview

    FileUtils.mkdir_p(File.dirname(target))
    if occupied
      @backup ||= Dir.mktmpdir('dotfiles-backup-', HOME)
      backup = File.join(@backup, target.delete_prefix(HOME + '/'))
      FileUtils.mkdir_p(File.dirname(backup))
      File.rename(target, backup)
      puts "  saved #{backup}"
    end
    begin
      yield
    rescue StandardError
      File.rename(backup, target) if backup && !File.exist?(target) && !File.symlink?(target)
      raise
    end
  end
end

desc 'Preview changes without writing files or probing GPG'
task(:preview) { Installer.new(preview: true).install }

desc 'Install missing dotfiles. REPLACE_ALL=true backs up conflicts first'
task(:install) { Installer.new.install }

desc 'Regenerate only the managed Git defaults'
task :gitconfig do
  ENV['REPLACE_ALL'] = 'true'
  Installer.new.install_git
end

task default: :install

desc 'Install the clean-disk schedule (Mon + Thu 12:30)'
task :launchd do
  label = 'au.xmo.clean-disk'
  target = File.join(HOME, 'Library/LaunchAgents', "#{label}.plist")
  template = File.read(File.join(ROOT, "launchd/#{label}.plist.erb"))
  xml = ERB.new(template).result(binding)
  if ENV['DRY_RUN'] == 'true'
    puts xml
    next
  end

  FileUtils.mkdir_p(File.join(HOME, '.cache/xmo-cleanup'))
  FileUtils.mkdir_p(File.dirname(target))
  Tempfile.create(label, File.dirname(target)) do |file|
    file.write(xml)
    file.close
    abort 'Invalid launch agent' unless system('plutil', '-lint', file.path)
    File.rename(file.path, target)
  end
  domain = "gui/#{Process.uid}"
  system('launchctl', 'bootout', "#{domain}/#{label}", err: File::NULL)
  abort "Cannot load #{target}" unless system('launchctl', 'bootstrap', domain, target)
  puts "Loaded #{label} for Mondays and Thursdays at 12:30"
end

private
# Ensure GPG_SIGNING_KEY is set, auto-detecting or prompting if needed
def ensure_gpg_signing_key
  return if ENV['GPG_SIGNING_KEY'] && !ENV['GPG_SIGNING_KEY'].empty?

  puts "\n⚠️  GPG_SIGNING_KEY not set. Detecting available keys..."

  keys = detect_gpg_keys
  if keys.empty?
    puts "  No GPG keys found. Skipping (run 'gpg --gen-key' to create one)."
    return
  end

  selected_key = if keys.length == 1
                   puts "  Found: #{keys.first[:id]} (#{keys.first[:uid]})"
                   keys.first[:id]
                 else
                   prompt_for_gpg_key(keys)
                 end

  return unless selected_key

  ENV['GPG_SIGNING_KEY'] = selected_key
  save_gpg_key_to_localrc(selected_key)
end

def detect_gpg_keys
  output = `gpg --list-secret-keys --keyid-format LONG 2>/dev/null`
  keys = []

  output.scan(/^sec\s+\w+\/(\w+).*?\nuid\s+\[.*?\]\s+(.+)$/m) do |id, uid|
    keys << { id: id, uid: uid.strip }
  end

  keys
end

def prompt_for_gpg_key(keys)
  puts "  Multiple GPG keys found:"
  keys.each_with_index do |key, i|
    puts "    #{i + 1}) #{key[:id]} - #{key[:uid]}"
  end

  print "  Select key [1]: "
  choice = $stdin.gets
  return unless choice

  choice = choice.chomp
  choice = '1' if choice.empty?

  index = choice.to_i - 1
  if index >= 0 && index < keys.length
    keys[index][:id]
  else
    puts "  Invalid choice, skipping."
    nil
  end
end

def save_gpg_key_to_localrc(key)
  # Use .localrc for machine-specific settings (not tracked in git)
  localrc_path = File.join(HOME, '.localrc')
  abort 'Refusing to write through a linked .localrc' if File.symlink?(localrc_path)
  content = File.exist?(localrc_path) ? File.read(localrc_path) : ''

  if content.match?(/^export GPG_SIGNING_KEY=/)
    content.gsub!(/^export GPG_SIGNING_KEY=.*$/, "export GPG_SIGNING_KEY=\"#{key}\"")
  else
    content += "\nexport GPG_SIGNING_KEY=\"#{key}\"\n"
  end

  Tempfile.create('.localrc-', HOME) do |file|
    file.write(content)
    file.close
    File.rename(file.path, localrc_path)
  end
  puts "  ✅ Saved GPG_SIGNING_KEY=#{key} to ~/.localrc"
  puts "  ℹ️  Run 'rake gitconfig' to regenerate ~/.gitconfig with the new key."
end
