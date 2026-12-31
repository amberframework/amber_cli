require "./probe_grant_model_names"

# One model for each way a field can take the place of what every Grant model
# has. Each is written as the generators would write it without the refusal.
class GrantModelNamesTakenReader < Grant::Base
  connection primary
  table grant_model_names_taken_readers
  column id : Int64, primary: true
  column attributes : String?
  timestamps
end

class GrantModelNamesTakenQuestion < Grant::Base
  connection primary
  table grant_model_names_taken_questions
  column id : Int64, primary: true
  column persisted : Bool?
  timestamps
end

class GrantModelNamesTakenBang < Grant::Base
  connection primary
  table grant_model_names_taken_bangs
  column id : Int64, primary: true
  column not_nil : String?
  timestamps
end

class GrantModelNamesTakenDerivedName < Grant::Base
  connection primary
  table grant_model_names_taken_derived_names
  column id : Int64, primary: true
  belongs_to :saved_change_to, class_name: GrantModelNamesOwner
  timestamps
end

class GrantModelNamesTakenFinalizer < Grant::Base
  connection primary
  table grant_model_names_taken_finalizers
  column id : Int64, primary: true
  column finalize : String?
  timestamps
end

class GrantModelNamesTakenTwice < Grant::Base
  connection primary
  table grant_model_names_taken_twices
  column id : Int64, primary: true
  column title : String?
  column title_was : String?
  timestamps
end

# References whose names are free, because a reference defines no `NAME?` and
# Grant's own `transaction` takes a block.
class GrantModelNamesFreeReferences < Grant::Base
  connection primary
  table grant_model_names_free_references
  column id : Int64, primary: true
  belongs_to :persisted, class_name: GrantModelNamesOwner
  belongs_to :transaction, class_name: GrantModelNamesOwner
  timestamps
end
