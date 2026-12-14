# frozen_string_literal: true

module Rulepack
  # Dynamic Schema Engine
  # Parses and applies constraints defined in data/platforms/<agent>.yaml
  module SchemaEngine
    module_function

    # Apply schema rules to content based on the target format profile
    # target_format: 'directory', 'import', 'skill', or 'skill-bundle'
    def apply(content, format_profile, target_format)
      return content if format_profile.nil? || format_profile.empty?

      # Determine which section of the schema to apply
      schema_section = %w[skill skill-bundle].include?(target_format) ? :skills : :rules
      ruleset = format_profile[schema_section]
      return content unless ruleset

      processed_content = content.dup

      # 1. Apply frontmatter policy
      if ruleset[:frontmatter] == 'strip'
        processed_content = Rulepack::Path.strip_frontmatter(processed_content)
      end

      # 2-4. Emoji, heading, bullet and depth rules apply only outside
      # YAML frontmatter and fenced code blocks — inside them those
      # characters are data (frontmatter values, code samples), not
      # markdown structure. (Setext conversion previously turned the
      # closing '---' of frontmatter into a '##' heading.)
      if ruleset[:emoji_policy] == 'strip'
        emoji_regex = /[\u{1F600}-\u{1F64F}\u{1F300}-\u{1F5FF}\u{1F680}-\u{1F6FF}\u{1F700}-\u{1F77F}\u{1F780}-\u{1F7FF}\u{1F800}-\u{1F8FF}\u{1F900}-\u{1F9FF}\u{1FA00}-\u{1FA6F}\u{1FA70}-\u{1FAFF}\u{2600}-\u{26FF}\u{2700}-\u{27BF}]/
        processed_content = map_unprotected(processed_content) do |chunk|
          chunk.gsub(emoji_regex, '').gsub(/ {2,}/, ' ')
        end
      end

      if ruleset[:heading_style].to_s == 'atx'
        processed_content = map_unprotected(processed_content) do |chunk|
          chunk.gsub(/^([ \t]*\S.*)\n={3,}[ \t]*$/) { "# #{$1.strip}" }
               .gsub(/^([ \t]*\S.*)\n-{3,}[ \t]*$/) { "## #{$1.strip}" }
        end
      end

      if ruleset[:bullet_style].to_s == 'dash'
        processed_content = map_unprotected(processed_content) do |chunk|
          chunk.gsub(/^([ \t]*)([*+])([ \t]+)/, '\1-\3')
        end
      end

      if ruleset[:max_heading_depth]
        max_depth = ruleset[:max_heading_depth].to_i
        if max_depth > 0
          processed_content = map_unprotected(processed_content) do |chunk|
            chunk.gsub(/^([ \t]*)(#{Regexp.escape('#' * (max_depth + 1))}#*)([ \t]+)/) do
              "#{$1}#{'#' * max_depth}#{$3}"
            end
          end
        end
      end

      processed_content
    end

    # Yield each unprotected chunk (outside frontmatter/fences) through the
    # block; protected chunks pass through verbatim.
    def map_unprotected(content)
      segments(content).map do |chunk, protected_chunk|
        protected_chunk ? chunk : yield(chunk)
      end.join
    end

    # Split content into [chunk, protected?] segments. Protected: a leading
    # YAML frontmatter block and fenced code blocks (``` or ~~~).
    def segments(content)
      result = []
      buffer = +''
      protected_buffer = nil
      flush = lambda do |buf, is_protected|
        result << [buf, is_protected] unless buf.empty?
      end

      lines = content.lines
      in_frontmatter = lines.first&.strip == '---'
      in_fence = false
      lines.each_with_index do |line, idx|
        stripped = line.strip
        if in_frontmatter
          protected_buffer = (protected_buffer || +'') + line
          if idx.positive? && (stripped == '---' || stripped == '...')
            flush.call(buffer, false); buffer = +''
            flush.call(protected_buffer, true); protected_buffer = nil
            in_frontmatter = false
          end
          next
        end

        if stripped.start_with?('```') || stripped.start_with?('~~~')
          if in_fence
            protected_buffer = (protected_buffer || +'') + line
            flush.call(protected_buffer, true); protected_buffer = nil
            in_fence = false
          else
            flush.call(buffer, false); buffer = +''
            protected_buffer = +line
            in_fence = true
          end
          next
        end

        if in_fence
          protected_buffer = (protected_buffer || +'') + line
        else
          buffer += line
        end
      end
      flush.call(buffer, false)
      flush.call(protected_buffer, true) if protected_buffer
      result
    end

    # Resolve effective translator:
    # 1. PKGBUILD explicit translate value wins
    # 2. Platform registry default_translator (from data/registry/platforms.yaml)
    # 3. nil (no translation)
    def resolve_translator(explicit_translate, _platform_id, target_format, platform_cfg = nil)
      return explicit_translate unless explicit_translate.nil?
      return nil unless platform_cfg

      format_key = "default_#{target_format.to_s.tr('-', '_')}_translator".to_sym
      platform_cfg[format_key] || platform_cfg[:default_translator]
    end

    # Resolve effective transformer:
    # 1. PKGBUILD explicit transformer value wins
    # 2. Platform registry default_transformer (falls back to 'copy')
    def resolve_transformer(explicit_transformer, _platform_id, _target_format, platform_cfg = nil)
      return explicit_transformer unless explicit_transformer.nil?
      return 'copy' unless platform_cfg

      platform_cfg[:default_transformer] || 'copy'
    end

  end
end
