# frozen_string_literal: true

# Security utilities for Rulepack.
#
# Centralizes security-critical operations that were previously duplicated
# across build_per_pkg.rb, skill_bundle_lazy.rb, and install_execute.rb.

module Rulepack
  module Security
    module_function

    # Recursively remove all symlinks (files and dirs) under a tree.
    # Used after cp_r to ensure untrusted git/url sources cannot plant symlinks
    # that later File.write / File.read calls would follow out of the build dir.
    def strip_symlinks_in_tree(root, log_prefix: nil)
      # Never descend through a symlinked root: callers pass extracted trees
      # they own, so a symlink root points outside the tree being stripped.
      return if File.symlink?(root)
      return unless Dir.exist?(root)

      # Walk manually and never descend into a symlinked directory:
      # Dir.glob('**/*') semantics for symlinked dirs vary by Ruby version,
      # and descending would unlink symlink entries *outside* the tree.
      stack = [root.to_s]
      until stack.empty?
        dir = stack.pop
        begin
          children = Dir.children(dir)
        rescue Errno::EACCES => e
          Rulepack::Logging.log_warn "Cannot list #{dir} while stripping symlinks: #{e.message}"
          next
        rescue Errno::ENOENT
          next
        end

        children.each do |name|
          entry = File.join(dir, name)
          if File.symlink?(entry)
            File.unlink(entry)
            if log_prefix
              Rulepack::Logging.log "    #{log_prefix} Removed untrusted symlink from tree: #{entry}"
            end
          elsif File.directory?(entry)
            stack << entry
          end
        rescue Errno::EACCES => e
          Rulepack::Logging.log_warn "Cannot strip symlink entry #{entry}: #{e.message}"
        rescue Errno::ENOENT
          next
        end
      end
    end
  end
end
