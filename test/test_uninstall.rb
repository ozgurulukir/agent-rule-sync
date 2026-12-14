





# frozen_string_literal: true

# Unit tests for uninstall_packages (index mutation)
# Tests in-place index modification without filesystem side effects

require_relative 'helper'
require 'yaml'

class TestUninstallPackages < Minitest::Test
  def setup
    @tmpdir = Dir.mktmpdir('ssot-uninstall-test-')
    @build_root = Pathname.new(@tmpdir)
    @ssot_root = @build_root.join('ssot')
    @build_dir = @ssot_root.join('build')
    @ssot_root.mkpath
    @build_dir.mkpath

    # Write a minimal build index for uninstall to reference
    build_index = {
      version: 3.0,
      packages: {
        memory: {
          pkgname: 'memory',
          pkgver: '1.0.0',
          targets: [
            { platform: 'opencode', format: 'directory', output: '00-memory.md', transformer: 'copy', install: { type: 'symlink' } }
          ]
        }
      }
    }
    (@build_dir / 'index.yaml').write(build_index.to_yaml)

    # Sandbox install target: uninstall resolves base_path from the real
    # platform registry (~/.config/opencode) unless project_root is given,
    # so tests must pass project_root: @build_root AND seed the file here —
    # otherwise dry_run: false tests delete the developer's real rules.
    sandbox_rule = @build_root.join('rules', '00-memory.md')
    sandbox_rule.parent.mkpath
    sandbox_rule.write("# memory\n")

    @index = {
      version: 3.0,
      generated: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'),
      packages: {
        memory: {
          pkgver: '1.0.0',
          pkgdesc: 'Memory rule',
          order: 0,
          installed: [
            { platform: 'opencode', version: '1.0.0', output: '00-memory.md', checksum: 'abc123', installed_at: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'), pkgrel: 1, epoch: 0 }
          ]
        }
      }
    }
  end

  def teardown
    FileUtils.rm_rf(@tmpdir)
  end

  def with_build_index_override
    # Temporarily scope the build index to our test build dir
    Rulepack::Common.with_paths(build_index_path: @build_dir.join('index.yaml')) do
      yield
    end
  end

  # ─── Index Mutation ──────────────────────────────────────────────────────────

  def test_uninstall_removes_installed_record_from_index
    with_build_index_override do
      uninstalled = Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, project_root: @build_root)
      assert_includes uninstalled, :memory, 'memory should be in uninstalled list'
      records = @index[:packages][:memory][:installed]
      assert_empty records, 'installed records should be removed after uninstall'
    end
  end

  def test_uninstall_modifies_index_in_place
    with_build_index_override do
      before_count = @index[:packages][:memory][:installed].size
      Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, project_root: @build_root)
      after_count = @index[:packages][:memory][:installed].size
      assert_equal before_count - 1, after_count, 'should have one fewer installed record'
    end
  end

  def test_uninstall_dry_run_does_not_modify_index
    with_build_index_override do
      before = @index[:packages][:memory][:installed].dup
      Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: true)
      assert_equal before, @index[:packages][:memory][:installed], 'dry-run should not modify index'
    end
  end

  def test_uninstall_returns_package_names
    with_build_index_override do
      result = Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, project_root: @build_root)
      assert_kind_of Array, result
      assert_includes result, :memory
    end
  end

  def test_uninstall_skips_not_installed_packages
    # No packages installed on a different platform
    with_build_index_override do
      result = Rulepack::InstallHelpers.uninstall_packages(@index, 'crush', dry_run: false, project_root: @build_root)
      assert_empty result, 'should return empty list when nothing is installed on platform'
    end
  end

  def test_uninstall_collects_packages_missing_from_build_index
    # A package in the installed index but absent from the build index cannot
    # be uninstalled — it must surface in the failures collector instead of
    # evaporating as a dropped nil (P-AR a).
    @index[:packages][:ghost] = {
      pkgver: '1.0.0',
      pkgdesc: 'Ghost package',
      order: 1,
      installed: [
        { platform: 'opencode', version: '1.0.0', output: 'ghost.md', checksum: 'deadbeef', installed_at: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'), pkgrel: 1, epoch: 0 }
      ]
    }
    with_build_index_override do
      failed = []
      uninstalled = Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, failures: failed, project_root: @build_root)
      entry = failed.find { |f| f[:package] == :ghost }
      refute_nil entry, 'ghost package should be reported as failed'
      assert_equal :missing_from_build_index, entry[:reason]
      refute_includes uninstalled, :ghost, 'ghost package must not count as uninstalled'
      assert_includes uninstalled, :memory, 'healthy package still uninstalls'
    end
  end

  def test_uninstall_collects_outputs_missing_from_build_index
    # Installed output has no matching build-index target (stale index after
    # an output rename): the record is kept, the package is NOT reported as
    # uninstalled, and the skip surfaces as a structured failure.
    stale_build_index = {
      version: 3.0,
      packages: {
        memory: {
          pkgname: 'memory',
          pkgver: '1.0.0',
          targets: [
            { platform: 'opencode', format: 'directory', output: 'renamed-memory.md', transformer: 'copy', install: { type: 'symlink' } }
          ]
        }
      }
    }
    with_build_index_override do
      Rulepack::Common.with_paths(build_index_path: @build_dir.join('stale.yaml')) do
        @build_dir.join('stale.yaml').write(stale_build_index.to_yaml)
        failed = []
        uninstalled = Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, failures: failed, project_root: @build_root)
        entry = failed.find { |f| f[:package] == :memory }
        refute_nil entry, 'skipped record should be reported as failed'
        assert_equal :records_skipped, entry[:reason]
        assert_equal ['00-memory.md'], entry[:outputs]
        assert_equal false, entry[:removed_any]
        assert_empty uninstalled, 'nothing was actually removed'
        # The installed record survives — nothing was removed.
        assert_equal 1, @index[:packages][:memory][:installed].size
      end
    end
  end

  def test_uninstall_falls_back_to_target_path_when_output_missing_from_build_index
    # Stale build index (output renamed) but the installed record carries
    # target_path: uninstall removes that file and the record instead of
    # stranding both as :records_skipped forever.
    stale_build_index = {
      version: 3.0,
      packages: {
        memory: {
          pkgname: 'memory',
          pkgver: '1.0.0',
          targets: [
            { platform: 'opencode', format: 'directory', output: 'renamed-memory.md', transformer: 'copy', install: { type: 'symlink' } }
          ]
        }
      }
    }
    installed_file = @build_root.join('installed', '00-memory.md')
    installed_file.parent.mkpath
    installed_file.write("# memory\n")
    @index[:packages][:memory][:installed].first[:target_path] = installed_file.to_s

    with_build_index_override do
      Rulepack::Common.with_paths(build_index_path: @build_dir.join('stale.yaml')) do
        @build_dir.join('stale.yaml').write(stale_build_index.to_yaml)
        failed = []
        uninstalled = Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, failures: failed, project_root: @build_root)
        assert_empty failed, 'target_path fallback must not report :records_skipped'
        assert_includes uninstalled, :memory
        refute installed_file.exist?, 'file at target_path should be removed'
        assert_empty @index[:packages][:memory][:installed], 'installed record should be removed'
      end
    end
  end

  def test_uninstall_target_path_fallback_respects_dry_run
    stale_build_index = {
      version: 3.0,
      packages: {
        memory: {
          pkgname: 'memory',
          pkgver: '1.0.0',
          targets: [
            { platform: 'opencode', format: 'directory', output: 'renamed-memory.md', transformer: 'copy', install: { type: 'symlink' } }
          ]
        }
      }
    }
    installed_file = @build_root.join('installed', '00-memory.md')
    installed_file.parent.mkpath
    installed_file.write("# memory\n")
    @index[:packages][:memory][:installed].first[:target_path] = installed_file.to_s

    with_build_index_override do
      Rulepack::Common.with_paths(build_index_path: @build_dir.join('stale.yaml')) do
        @build_dir.join('stale.yaml').write(stale_build_index.to_yaml)
        failed = []
        Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: true, failures: failed, project_root: @build_root)
        assert_empty failed, 'dry-run target_path fallback counts as removed, not skipped'
        assert installed_file.exist?, 'dry-run must not delete the file'
        assert_equal 1, @index[:packages][:memory][:installed].size, 'dry-run must not modify the index'
      end
    end
  end

  def test_uninstall_target_path_outside_base_is_not_deleted_and_records_skipped
    stale_build_index = {
      version: 3.0,
      packages: {
        memory: {
          pkgname: 'memory',
          pkgver: '1.0.0',
          targets: [
            { platform: 'opencode', format: 'directory', output: 'renamed-memory.md', transformer: 'copy', install: { type: 'symlink' } }
          ]
        }
      }
    }
    outside_dir = Dir.mktmpdir('rulepack-uninstall-outside-')
    begin
      outside_file = Pathname.new(outside_dir).join('00-memory.md')
      outside_file.write("# outside\n")
      @index[:packages][:memory][:installed].first[:target_path] = outside_file.to_s

      with_build_index_override do
        Rulepack::Common.with_paths(build_index_path: @build_dir.join('stale.yaml')) do
          @build_dir.join('stale.yaml').write(stale_build_index.to_yaml)
          failed = []
          uninstalled = Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, failures: failed, project_root: @build_root)
          entry = failed.find { |f| f[:package] == :memory }
          refute_nil entry, 'outside-base target_path should be reported as failed'
          assert_equal :records_skipped, entry[:reason]
          assert_equal ['00-memory.md'], entry[:outputs]
          assert_empty uninstalled
          assert outside_file.exist?, 'file outside base_path must not be deleted'
          assert_equal 1, @index[:packages][:memory][:installed].size
        end
      end
    ensure
      FileUtils.rm_rf(outside_dir)
    end
  end

  def test_uninstall_target_path_shared_agents_md_is_preserved
    stale_build_index = {
      version: 3.0,
      packages: {
        memory: {
          pkgname: 'memory',
          pkgver: '1.0.0',
          targets: [
            { platform: 'opencode', format: 'directory', output: 'renamed-memory.md', transformer: 'copy', install: { type: 'symlink' } }
          ]
        }
      }
    }
    shared_file = @build_root.join('AGENTS.md')
    shared_file.write("# My own instructions\n\nuser content\n")
    @index[:packages][:memory][:installed].first[:target_path] = shared_file.to_s

    with_build_index_override do
      Rulepack::Common.with_paths(build_index_path: @build_dir.join('stale.yaml')) do
        @build_dir.join('stale.yaml').write(stale_build_index.to_yaml)
        failed = []
        uninstalled = Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, failures: failed, project_root: @build_root)
        assert_empty failed, 'shared-file fallback must not report :records_skipped'
        assert_includes uninstalled, :memory
        assert shared_file.exist?, 'shared AGENTS.md must be preserved, not deleted whole'
        assert_equal "# My own instructions\n\nuser content\n", shared_file.read
      end
    end
  end

  def test_uninstall_empty_skill_bundle_target_dir_does_not_remove_skills_root
    build_index = {
      version: 3.0,
      packages: {
        memory: {
          pkgname: 'memory',
          pkgver: '1.0.0',
          targets: [
            { platform: 'opencode', format: 'skill-bundle', output: '.', install: { type: 'copy', target_dir: '' } }
          ]
        }
      }
    }
    @index[:packages][:memory][:installed].first[:output] = '.'
    skills_root = @build_root.join('skills')
    skills_root.mkpath
    sentinel = skills_root.join('sentinel.txt')
    sentinel.write("keep me\n")
    other = skills_root.join('other-bundle')
    other.mkpath
    other.join('SKILL.md').write("other\n")

    with_build_index_override do
      Rulepack::Common.with_paths(build_index_path: @build_dir.join('empty-target.yaml')) do
        @build_dir.join('empty-target.yaml').write(build_index.to_yaml)
        assert_raises(Rulepack::ConfigError) do
          Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, project_root: @build_root)
        end
      end
    end
    assert skills_root.directory?, 'skills root must not be removed'
    assert sentinel.exist?, 'skills root contents must be preserved'
    assert other.join('SKILL.md').exist?
  end

  def test_uninstall_does_not_write_index_to_disk
    # Verify uninstall only modifies in-memory index
    with_build_index_override do
      index_file = @ssot_root.join('index.yaml')
      # Write index to disk before uninstall
      index_file.write(@index.to_yaml)
      original_content = index_file.read

      Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, project_root: @build_root)
      # On-disk index should be unchanged (uninstall_packages doesn't write)
      assert_equal original_content, index_file.read, 'uninstall should not write index to disk'
    end
  end

  # ─── Return Value ────────────────────────────────────────────────────────────

  def test_uninstall_dedupes_package_names
    # If a package has multiple records for same platform, name appears once in result
    @index[:packages][:memory][:installed] += [
      { platform: 'opencode', version: '1.0.0', output: 'memory-rule.md', checksum: 'def456', installed_at: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'), pkgrel: 1, epoch: 0 }
    ]
    with_build_index_override do
      result = Rulepack::InstallHelpers.uninstall_packages(@index, 'opencode', dry_run: false, project_root: @build_root)
      assert_equal 1, result.count(:memory), 'memory should appear only once in result'
    end
  end
end
