module ScoutCoder
  desc 'Inspect the loaded entity registry. Filter by exact Ruby entity type (e.g. AGSTF) or prefix; compact returns only qualified module names. Source paths are candidates in the current checkout, not runtime provenance.'
  input :entity_type, :string, 'Exact qualified Ruby entity module name (e.g. AGSTF or AGS::Gene); omit to list all', nil, nofile: true
  input :prefix, :string, 'Optional qualified module-name prefix', nil, nofile: true
  input :compact, :boolean, 'Return only sorted qualified Ruby module names', false
  task :list_entities => :json do |entity_type, prefix, compact|
    entities = EntityDefinitionSupport.entity_modules
    entities = entities.select { |entity| entity.name.to_s == entity_type.to_s } unless entity_type.nil? || entity_type.to_s.empty?
    entities = entities.select { |entity| entity.name.to_s.start_with?(prefix.to_s) } unless prefix.nil? || prefix.to_s.empty?
    if compact
      entities.map { |entity| entity.name.to_s }.sort
    else
      root = EntityDefinitionSupport.inspection_root
      entities.map { |entity| EntityDefinitionSupport.entity_inspection(entity, root) }.sort_by { |entry| entry[:name] }
    end
  end
  export_exec :list_entities
end
