# frozen_string_literal: true

require "tempfile"
require "yaml"
require "pathname"
require "fileutils"

module Rulepack
  module IO
    module_function

    # Read a text file as UTF-8. Defensive fallback for environments where the
    # default external encoding has not been set to UTF-8.
    def read_text(path)
      Pathname.new(path).read(encoding: Encoding::UTF_8)
    end

    # Read a binary file without transcoding.
    def read_binary(path)
      Pathname.new(path).binread
    end

    def load_yaml(path)
      content = read_text(path)
      YAML.safe_load(content, permitted_classes: [Symbol, Pathname], symbolize_names: true)
    end

    # Write YAML atomically
    def write_yaml_atomic(path, data)
      yaml_content = data.to_yaml
      atomic_write(path, yaml_content)
    end

    # Atomic write: write content to temp file then rename.
    # On Windows, File.rename can fail with EACCES when the destination
    # exists and is locked (antivirus, file handles). Fall back to
    # delete-then-rename, then copy-then-delete as a last resort.
    def atomic_write(path, content)
      path = Pathname.new(path)
      path.dirname.mkpath

      Tempfile.create(['rulepack', path.extname], path.dirname) do |tmp|
        tmp.write(content)
        tmp.flush
        tmp.close

        tmp_path = tmp.path
        dest_path = path.to_s

        begin
          File.rename(tmp_path, dest_path)
        rescue Errno::EACCES, Errno::EPERM
          begin
            FileUtils.rm_f(dest_path)
            File.rename(tmp_path, dest_path)
          rescue Errno::EACCES, Errno::EPERM
            FileUtils.cp(tmp_path, dest_path)
            FileUtils.rm_f(tmp_path)
          end
        end
      end
    end

    # Append to file atomically (create if doesn't exist)
    def safe_append(path, content)
      path = Pathname.new(path)
      path.dirname.mkpath

      File.open(path.to_s, File::WRONLY | File::CREAT | File::APPEND, 0600) { |f| f.write(content) }
    end

    # Update content wrapped in markers (idempotent)
    def update_marked_content(path, pkgname, content)
      path = Pathname.new(path)
      start_marker = "<!-- rulepack:#{pkgname} start -->"
      end_marker = "<!-- rulepack:#{pkgname} end -->"

      new_block = "#{start_marker}\n#{content}\n#{end_marker}"

      if path.exist?
        existing = path.read
        start_idx = existing.index(start_marker)
        end_idx = existing.index(end_marker)
        if start_idx && end_idx && start_idx < end_idx
          # Replace existing block. Reversed markers (end before start)
          # never match the pattern — treat them as absent and append.
          pattern = /#{Regexp.escape(start_marker)}.*?#{Regexp.escape(end_marker)}/m
          # Replace the FIRST block in place and drop any duplicate blocks
          # of the same package after it: verify_checksum hashes all blocks
          # joined, so a stale duplicate would drift forever. (Removing
          # duplicates after substitution would delete the new block too —
          # it carries the same markers.)
          first = existing.match(pattern)
          prefix = existing[0...first.begin(0)]
          suffix = existing[first.end(0)..].gsub(pattern, '')
          updated = prefix + new_block + suffix
          atomic_write(path, updated)
          :updated
        else
          # Append new block (with separation if file not empty)
          sep = if existing.empty? || existing.end_with?("\n\n")
                  ''
                elsif existing.end_with?("\n")
                  "\n"
                else
                  "\n\n"
                end
          safe_append(path, sep + new_block)
          :appended
        end
      else
        # Create new file
        atomic_write(path, new_block)
        :created
      end
    end

    # Remove content wrapped in markers (surgical excision)
    # Returns :removed if content was excised, :file_removed if file was empty and deleted, :not_found if markers missing
    def remove_marked_content(path, pkgname)
      path = Pathname.new(path)
      return :not_found unless path.exist?

      start_marker = "<!-- rulepack:#{pkgname} start -->"
      end_marker = "<!-- rulepack:#{pkgname} end -->"

      content = path.read
      start_idx = content.index(start_marker)
      end_idx = content.index(end_marker)
      # Reversed markers: the pattern below can never match, so claiming
      # :removed while leaving the file untouched would lie to callers.
      return :not_found unless start_idx && end_idx && start_idx < end_idx

      # Excise each marked region by index splicing, tidying only the seam
      # where the block was. Never reformat the rest of the user's file:
      # no global blank-line collapse, no whole-file strip.
      updated = content.dup
      loop do
        s = updated.index(start_marker)
        break unless s

        e = updated.index(end_marker, s)
        break unless e

        e_end = e + end_marker.length
        e_end += 1 if updated[e_end] == "\n"
        before = updated[0...s]
        after = updated[e_end..] || ''
        if before.empty?
          updated = after.sub(/\A\n+/, '')
        elsif after.empty?
          updated = before.sub(/\n+\z/, "\n")
        else
          trailing = before[/\n*\z/].length
          leading = after[/\A\n*/].length
          keep = [trailing + leading, 2].min
          updated = before.sub(/\n*\z/, "\n" * keep) + after.sub(/\A\n*/, '')
        end
      end
      return :not_found if updated == content

      if updated.strip.empty?
        path.unlink
        :file_removed
      else
        result = updated.end_with?("\n") ? updated : "#{updated}\n"
        atomic_write(path, result)
        :removed
      end
    end

    def deep_merge(base, override)
      merger = proc { |_key, v1, v2|
        if v1.is_a?(Hash) && v2.is_a?(Hash)
          v1.merge(v2, &merger)
        elsif v1.is_a?(Array) && v2.is_a?(Array)
          v1 | v2
        else
          v2
        end
      }
      base.merge(override, &merger)
    end
  end
end
