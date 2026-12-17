# frozen_string_literal: true

require 'find'

# Never pass filenames through a line-oriented sort or a shell read.
root, total, cap, days, run = ARGV
total_kb = Integer(total)
cap_kb = Integer(cap)
now = Time.now
protected_since = now - (3 * 86_400)
# Match the preceding find -mtime +N when estimating a preview.
age_cutoff = now - ((Integer(days) + 1) * 86_400)
abort 'Refusing a linked session directory' unless File.realpath(root) == root

candidates = []
Find.find(root, ignore_error: false) do |path|
  stat = File.lstat(path)
  next unless stat.file? && stat.mtime < protected_since

  kb = (stat.blocks + 1) / 2
  if run == 'false' && stat.mtime <= age_cutoff
    total_kb -= kb
  else
    candidates << [stat.mtime, path, stat, kb]
  end
end

count = freed_kb = 0
candidates.sort_by!(&:first)
candidates.each do |mtime, path, stat, kb|
  break if total_kb - freed_kb <= cap_kb

  if run == 'true'
    current = File.lstat(path)
    next unless current.file? && current.ino == stat.ino && current.dev == stat.dev && current.mtime == mtime

    File.unlink(path)
  end
  count += 1
  freed_kb += kb
end
puts [count, freed_kb, [total_kb - freed_kb, 0].max].join(' ')
