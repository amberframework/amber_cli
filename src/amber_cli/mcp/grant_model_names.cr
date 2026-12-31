module AmberCLI::MCP
  # What the pinned Grant defines, written by scripts/write_grant_model_names.cr
  # and compared with Grant itself in the spec.
  module GrantModelNames
    # The methods `column NAME` defines, with `*` for the name.
    LIST_OF_COLUMN_ACCESSORS = %w[
      * *! *= *? *_before_last_save *_before_type_cast *_came_from_user? *_change *_change_to_be_saved
      *_changed? *_in_database *_previously_changed? *_previously_was *_was *_will_change! restore_*!
      saved_change_to_* saved_change_to_*? will_save_change_to_*?
    ]

    # The methods `belongs_to :NAME` defines besides those of its `NAME_id` column.
    LIST_OF_REFERENCE_ACCESSORS = %w[
      * *! *= *_changed? *_previously_changed? build_* create_* create_*! reload_* reset_*
    ]

    # The methods every generated model already has that answer the same call as
    # an accessor: without a block and without an argument, or one for `name=`.
    LIST_OF_METHODS = Set.new(%w[
      abort! after_commit after_create after_create_commit after_destroy after_destroy_commit after_find
      after_initialize after_rollback after_save after_save_commit after_touch after_update after_update_commit
      after_validation aggregation_changes around_halted? assign_attributes attribute_names attributes
      attributes= attributes_in_database before_create before_destroy before_save before_update
      before_validation cache_key cache_key_with_version cache_version capture_column_values_for_transaction
      capture_mutation_baselines capture_original_attributes changed changed? changed_attribute_names_to_save
      changed_attributes changed_for_autosave? changes changes_applied changes_to_save class
      clear_assigned_attributes clear_attribute_changes clear_before_type_cast clear_changes_information
      clear_commit_callbacks clear_dirty_state clear_encryption_cache clear_loaded_associations clone colorize
      content_values created_at created_at! created_at= created_at? created_at_before_last_save
      created_at_before_type_cast created_at_came_from_user? created_at_change created_at_change_to_be_saved
      created_at_changed? created_at_in_database created_at_previously_changed? created_at_previously_was
      created_at_was created_at_will_change! crystal_type_id custom_attribute_names decrypt delete destroy
      destroy! destroyed? destroyed_by_association destroyed_by_association= dirty_originals dirty_pending
      dirty_tracking_hashes dup encrypt encrypted_attribute_cache enlist_transaction_record
      ensure_dirty_tracking_initialized errors establish_initial_dirty_baseline extra_attributes
      forced_change_names frozen? guard_writes! has_changes_to_save? hash id id! id= id? id_before_last_save
      id_before_type_cast id_came_from_user? id_change id_change_to_be_saved id_changed? id_in_database
      id_previously_changed? id_previously_was id_was id_will_change! in? initialize inspect invalid? itself
      loaded_associations lock! mark_destroyed mark_for_destruction mark_readonly marked_for_destruction?
      nested_attributes_data new_record= new_record? no_touching? not_nil! object_id persisted? pretty_inspect
      previous_changes primary_key_value primary_key_values readonly! readonly? refresh_dirty refresh_mutations
      reload reload_with_lock reset_destruction restore_attributes restore_created_at! restore_id!
      restore_updated_at! run_commit_callbacks run_rollback_callbacks save save! save_failure_error
      saved_change_to_created_at saved_change_to_created_at? saved_change_to_id saved_change_to_id?
      saved_change_to_updated_at saved_change_to_updated_at? saved_changes set_timestamps signed_id
      signed_id_key slice strict_loading strict_loading! strict_loading= strict_loading? strict_loading_mode
      strict_loading_n_plus_one_only? to_h to_json to_key to_param to_pretty_json to_s to_yaml touch update
      update! update_columns updated_at updated_at! updated_at= updated_at? updated_at_before_last_save
      updated_at_before_type_cast updated_at_came_from_user? updated_at_change updated_at_change_to_be_saved
      updated_at_changed? updated_at_in_database updated_at_previously_changed? updated_at_previously_was
      updated_at_was updated_at_will_change! valid? validate validate! validation_context validation_contexts
      values_at virtual_attribute_names will_save_change_to_created_at? will_save_change_to_id?
      will_save_change_to_updated_at?
    ])

    # The instance variables every generated model already has.
    LIST_OF_VARIABLES = Set.new(%w[
      aggregation_changes assigned_attributes attributes_before_type_cast changed_attributes created_at
      destroyed destroyed_by_association dirty_tracking_suspended encrypted_attribute_cache errors
      extra_attributes forced_changes id last_save_failed_validation last_save_statement_error
      loaded_associations new_record original_attributes previous_changes readonly strict_loading
      strict_loading_mode unconvertible_inputs updated_at validation_contexts
    ])

    # The constants that a name inside a model means before a model of the application.
    LIST_OF_CONSTANTS = Set.new(%w[
      Abort AggregationMeta BlockScopes BuiltIn CALLBACKS ClassMethods ConnectionContext Container Contribution
      Deferred DirtyValue Handle HasOneWriter IdValue InvalidSavepointNameError IsolationLevel Migrator
      MissingPrimaryKeyError MissingWhereClauseError NotFound NotOpenError NotUnique Options OwnerNotSaved
      PolymorphicProxy PoolClassMethods PreservedIOError ReadOnlyError RelationEntry ReplicaLagTracker
      RestrictError Rollback SavepointMarker ScopeEntry ScopedRawSqlError SerializationError Strict
      SupportedArrayTypes ThroughChain ThroughChainError ThroughWriteError ThroughWriter TransactionState Type
      TypeCasters TypeNotSetError UNFILTERED Unfiltered UnknownEventError UnknownTypeError Unmapped
      UnscopedEntry Validations ValueObjectError VirtualAttributeRegistry
    ])
  end
end
