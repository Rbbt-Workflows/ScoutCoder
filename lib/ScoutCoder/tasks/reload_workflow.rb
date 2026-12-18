# The explicit reload tool is also available without the optional path kinds.
require_relative '../path_kinds/workflow_reload'

# Promoted task: documentation lives in README.md (## reload_workflow), not desc.
module ScoutCoder

  input :root, :string, 'Workflow checkout root (a directory containing workflow.rb); defaults to the current repo', 'current', nofile: true
  input :full_report, :boolean, 'Include the complete purged-feature inventory (the purged array) in the receipt; the default receipt reports the purge count only', false, nofile: true
  task :reload_workflow => :json do |root, full_report|
    begin
      if root.nil? || root.to_s.empty? || root.to_s == 'current'
        root = ScoutCoder::EntityDefinitionSupport.current_checkout_root
        raise ParameterException, 'No owning workflow.rb found from the current working directory; pass the checkout root explicitly' unless root
      end
      report = ScoutCoder::WorkflowReload.reload_workflow!(root: root)
      # The module object is not JSON-serializable; name it for the report.
      report['workflow'] = report['workflow'].name
      # Presentation-level compaction only (v3 consolidation, B2): the
      # helper's contract is unchanged — WorkflowReload.reload_workflow!
      # still returns the full `purged` array, and PROMOTION_POST_MOVE keeps
      # summarizing it as a count. This agent-facing receipt carries the
      # count by default (a large checkout purges dozens of feature entries,
      # which previously dominated the receipt size) and includes the full
      # inventory only on explicit request. Reload behaviour, job-cache
      # invalidation semantics and tool-schema effects are NOT changed here.
      purged = report.delete('purged')
      report['purged_count'] = purged.length
      report['purged'] = purged if full_report
      report
    rescue ParameterException
      raise
    rescue StandardError => error
      raise ParameterException, "reload_workflow failed: #{error.class}: #{error.message}"
    end
  end
  export_exec :reload_workflow

end
