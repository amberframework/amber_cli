require "compiler/crystal/syntax"
require "ecr"
require "../core/base_command"
require "../config"
require "../routes/read_written_routes"
require "../generators/exact_amount_field"
require "../generators/choose_next_migration_version"
require "../../amber_lsp/rules/library/support/vague_name"

# The `generate` command creates models, controllers, migrations, scaffolds,
# jobs, mailers, schemas, and channels for an Amber V2 application.
#
# ## Usage
# ```
# amber generate [TYPE][NAME][FIELDS...]
# ```
#
# ## Types
# - `model` - Generate a model with migration
# - `controller` - Generate a controller with actions
# - `scaffold` - Generate model, controller, views, and migration
# - `migration` - Generate a blank migration file
# - `mailer` - Generate a mailer class (Amber::Mailer::Base)
# - `job` - Generate a background job class (Amber::Jobs::Job)
# - `schema` - Generate a schema definition (Amber::Schema::Definition)
# - `channel` - Generate a WebSocket channel (Amber::WebSockets::Channel)
# - `api` - Generate API-only controller with model
# - `auth` - Generate authentication system
#
# ## Examples
# ```
# amber generate model User name:string email:string
# amber generate controller Posts index show create update destroy
# amber generate scaffold Article title:string body:text published:bool
# amber generate migration AddStatusToUsers
# amber generate job SendNotification --queue=mailers --max-retries=5
# amber generate mailer User --actions=welcome,notify
# amber generate schema User name:string email:string:required age:int32
# amber generate channel Chat
# amber generate api Product name:string price:float
# ```
module AmberCLI::Commands
  class GenerateCommand < AmberCLI::Core::BaseCommand
    VALID_TYPES     = %w[model controller scaffold migration mailer job schema channel api auth]
    PREVIEW_TYPES   = %w[api auth]
    FILE_GENERATORS = %w[model scaffold]

    FIELD_TYPE_MAP = {
      "string"    => "String",
      "text"      => "String",
      "integer"   => "Int32",
      "int"       => "Int32",
      "int32"     => "Int32",
      "int64"     => "Int64",
      "float"     => "Float64",
      "float64"   => "Float64",
      "decimal"   => "Grant::Decimal128",
      "money"     => "Grant::Money",
      "bool"      => "Bool",
      "boolean"   => "Bool",
      "time"      => "Time",
      "timestamp" => "Time",
      "reference" => "Int64",
      "uuid"      => "String",
      "email"     => "String",
    }

    # Maps CLI field types to Schema field types with default options.
    # Amounts (decimal, money) travel as text, a JSON string, so that every digit is kept.
    SCHEMA_TYPE_MAP = {
      "string"    => {type: "String", options: ""},
      "text"      => {type: "String", options: ""},
      "integer"   => {type: "Int32", options: ""},
      "int"       => {type: "Int32", options: ""},
      "int32"     => {type: "Int32", options: ""},
      "int64"     => {type: "Int64", options: ""},
      "float"     => {type: "Float64", options: ""},
      "float64"   => {type: "Float64", options: ""},
      "decimal"   => {type: "String", options: ""},
      "money"     => {type: "String", options: ""},
      "bool"      => {type: "Bool", options: ""},
      "boolean"   => {type: "Bool", options: ""},
      "time"      => {type: "Time", options: ", format: \"datetime\""},
      "timestamp" => {type: "Time", options: ", format: \"datetime\""},
      "email"     => {type: "String", options: ", format: \"email\""},
      "uuid"      => {type: "String", options: ", format: \"uuid\""},
      "reference" => {type: "Int64", options: ""},
    }

    DEFAULT_AUTH_MODEL_NAME = "User"

    # Shown when the name argument is empty or only spaces.
    EMPTY_NAME_MESSAGE = "The name is empty; write one after the generator type, such as: amber generate model Pet"

    # Generators that write a controller inheriting from ApplicationController.
    CONTROLLER_GENERATOR_TYPES = %w[controller scaffold api auth]

    WEB_ROUTES_ANCHOR       = "  routes :web do"
    LEAN_READ_ROUTES_ANCHOR = "  routes :lean_read do"

    getter generator_type : String = ""
    getter name : String = ""
    getter fields : Array(Tuple(String, String)) = [] of Tuple(String, String)
    getter actions : Array(String) = [] of String

    # Association names for `name:reference` fields. Each one becomes a
    # `belongs_to` and a `<name>_id` foreign key column.
    getter references : Array(String) = [] of String

    # Precision, scale, and currency of each `decimal` and `money` field, by field name.
    getter exact_amount_fields = {} of String => AmberCLI::Generators::ExactAmountField

    # Job generator options
    getter queue_name : String = "default"
    getter max_retries : Int32 = 3

    # Mailer generator options
    getter mailer_actions : Array(String) = ["welcome"]

    # Schema generator options
    getter schema_fields : Array(Tuple(String, String, Bool)) = [] of Tuple(String, String, Bool)

    # Channel generator options
    getter topics : Array(String) = [] of String

    def help_description : String
      <<-HELP
      Generate application components for Amber V2

      Usage: amber generate [TYPE] [NAME] [FIELDS...]

      Types:
        model       Generate a model with migration
        controller  Generate a controller with actions
        scaffold    Generate model, schema, controller, views, and migration
        migration   Generate a blank migration file
        mailer      Generate a mailer class (Amber::Mailer::Base)
        job         Generate a background job (Amber::Jobs::Job)
        schema      Generate a schema definition (Amber::Schema::Definition)
        channel     Generate a WebSocket channel (Amber::WebSockets::Channel)
        api         Generate API-only controller with model
        auth        Generate authentication system

      Field format: name:type[:required]
        string, text, integer, int64, float, decimal, money, bool, time, email, uuid, reference
        file (model and HTML scaffold only, e.g. photo:file or photo:file:required)

      Exact amounts (quote braces that hold a comma, or the shell expands them):
        price:decimal               Grant::Decimal128, NUMERIC(18,4)
        'price:decimal{12,2}'       precision 1 to 38, scale 0 to the precision
        total:money                 Grant::Money, NUMERIC(18,4) plus a total_currency column
        total:money{USD}            always USD, no currency column
        'total:money{18,2,USD}'     precision, scale, and a fixed currency
        On SQLite, sorting, ranges and comparisons are right up to 18 digits.

      Examples:
        amber generate model User name:string email:string
        amber generate controller Posts index show create update destroy
        amber generate scaffold Article title:string body:text published:bool
        amber generate migration AddStatusToUsers
        amber generate job SendNotification --queue=mailers --max-retries=5
        amber generate mailer User --actions=welcome,notify
        amber generate schema User name:string email:string:required age:int32
        amber generate channel Chat
        amber generate api Product name:string price:float
        amber generate scaffold Product price:decimal total:money
      HELP
    end

    def setup_command_options
      option_parser.separator ""
      option_parser.separator "Options:"

      option_parser.on("--queue=QUEUE", "Default queue name for jobs (default: \"default\")") do |queue|
        @queue_name = queue
      end

      option_parser.on("--max-retries=N", "Max retry attempts for jobs (default: 3)") do |retries|
        @max_retries = retries.to_i
      end

      option_parser.on("--actions=ACTIONS", "Comma-separated mailer actions (default: \"welcome\")") do |a|
        @mailer_actions = a.split(",").map(&.strip)
      end

      option_parser.on("--topics=TOPICS", "Comma-separated channel topics") do |topics|
        @topics = topics.split(",").map(&.strip)
      end
    end

    def validate_arguments
      if remaining_arguments.empty?
        error "Generator type is required"
        puts option_parser
        exit(1)
      end

      @generator_type = remaining_arguments[0].downcase

      unless VALID_TYPES.includes?(@generator_type)
        error "Invalid generator type: #{@generator_type}"
        info "Valid types: #{VALID_TYPES.join(", ")}"
        exit(1)
      end

      if remaining_arguments.size < 2 && generator_type != "auth"
        error "Name is required"
        puts option_parser
        exit(1)
      end

      @name = remaining_arguments[1]? || DEFAULT_AUTH_MODEL_NAME
      if name.blank?
        error EMPTY_NAME_MESSAGE
        exit(1)
      end

      # Parse remaining arguments as fields or actions
      (remaining_arguments[2..]? || [] of String).each do |arg|
        if arg.includes?(":")
          parts = arg.split(":")
          field_name = parts[0]
          field_type = read_field_type(field_name, parts[1])

          is_required = parts.size > 2 && parts[2].downcase == "required"
          if field_type == "reference"
            association_name = field_name.chomp("_id")
            references << association_name
            field_name = "#{association_name}_id"
            # Grant's belongs_to refuses a record whose parent does not exist, so
            # the schema and the column require the foreign key as well.
            is_required = true
          end

          @fields << {field_name, field_type}
          @schema_fields << {field_name, field_type, is_required}
        else
          @actions << arg
        end
      end
    rescue ex : AmberCLI::Generators::ExactAmountField::InvalidOptionsError
      error ex.message.to_s
      exit(1)
    end

    # The field type before any braces. `decimal{12,2}` and `money{18,4,USD}`
    # record their options in `exact_amount_fields`.
    private def read_field_type(field_name : String, type_text : String) : String
      field_type, brace, options_text = type_text.partition('{')
      field_type = field_type.downcase

      if AmberCLI::Generators::ExactAmountField.kind?(field_type)
        if !brace.empty? && !options_text.ends_with?('}')
          raise AmberCLI::Generators::ExactAmountField::InvalidOptionsError.new("#{field_name}: #{type_text} has no closing brace")
        end
        options = brace.empty? ? nil : options_text.rchop('}')
        exact_amount_fields[field_name] = AmberCLI::Generators::ExactAmountField.parse(field_name, field_type, options)
      elsif !brace.empty?
        raise AmberCLI::Generators::ExactAmountField::InvalidOptionsError.new("#{field_name}: #{field_type} takes no options in braces")
      elsif field_type == "file" && !FILE_GENERATORS.includes?(generator_type)
        error "Use #{field_name}:file with generate model or an HTML scaffold."
        exit(1)
      elsif field_type.matches?(/\A(decimal|money)\d+\z/)
        # An unquoted `price:decimal{12,2}` reaches us as `price:decimal12 price:decimal2`.
        raise AmberCLI::Generators::ExactAmountField::InvalidOptionsError.new(
          "#{field_name}: #{type_text} is not a field type; the shell expanded the braces, so quote the field: 'price:decimal{12,2}'")
      end

      field_type
    end

    def execute
      prepare_generation
      generate_requested_files
    end

    private def prepare_generation : Nil
      if PREVIEW_TYPES.includes?(generator_type)
        warning "#{generator_type} generation is a preview surface in this release candidate."
        warning "Review the generated authentication or API behavior before production use."
      end

      if File.exists?(".amber.yml") && File.read(".amber.yml").includes?("template: slang")
        warning "Amber V2 supports ECR only; generating ECR output despite the legacy Slang setting."
      end

      check_file_fields unless list_of_file_fields.empty?
      load_application_controller_first if CONTROLLER_GENERATOR_TYPES.includes?(generator_type)
    end

    private def generate_requested_files
      case generator_type
      when "model"
        generate_model
      when "controller"
        generate_controller
      when "scaffold"
        generate_scaffold
      when "migration"
        generate_migration
      when "mailer"
        generate_mailer
      when "job"
        generate_job
      when "schema"
        generate_schema
      when "channel"
        generate_channel
      when "api"
        generate_api
      when "auth"
        generate_auth
      else
        error "Unknown generator type: #{generator_type}"
        exit(1)
      end
    end

    # =========================================================================
    # Job Generator
    # =========================================================================

    private def generate_job
      info "Generating job: #{class_name}"

      job_path = "src/jobs/#{file_name}.cr"
      create_file(job_path, job_template)

      spec_path = "spec/jobs/#{file_name}_spec.cr"
      create_file(spec_path, job_spec_template)

      success "Job #{class_name} generated successfully!"
      puts ""
      info "Next steps:"
      info "  1. Add properties to your job class for the data it needs"
      info "  2. Implement the `perform` method with your job logic"
      info "  3. Register the job: Amber::Jobs.register(#{class_name})"
      info "  4. Enqueue: #{class_name}.new.enqueue"
    end

    private def job_template
      queue_override = if queue_name != "default"
                         <<-QUEUE

  # Queue this job will be enqueued to
  def self.queue : String
    "#{queue_name}"
  end
QUEUE
                       else
                         <<-QUEUE

  # Override to customize queue (default: "default")
  # def self.queue : String
  #   "#{queue_name}"
  # end
QUEUE
                       end

      retries_override = if max_retries != 3
                           <<-RETRIES

  # Maximum retry attempts before job is marked as dead
  def self.max_retries : Int32
    #{max_retries}
  end
RETRIES
                         else
                           <<-RETRIES

  # Override to customize max retries (default: 3)
  # def self.max_retries : Int32
  #   3
  # end
RETRIES
                         end

      <<-JOB
# Background job for #{class_name.underscore.gsub("_", " ")}.
#
# Enqueue this job:
#   #{class_name}.new.enqueue
#   #{class_name}.new.enqueue(delay: 5.minutes)
#   #{class_name}.new.enqueue(queue: "critical")
#
# See: https://github.com/amberframework/amber/blob/v2.0.0-rc.1/docs/guides/background-jobs.md
class #{class_name} < Amber::Jobs::Job
  include JSON::Serializable

  # Add your job properties here
  # property user_id : Int64

  def initialize
  end

  # Does the job's work. The worker calls it again when a failed job is retried.
  def perform : Nil
    # Implement your job logic here
  end
#{queue_override}
#{retries_override}
end

# Register the job for deserialization
Amber::Jobs.register(#{class_name})
JOB
    end

    private def job_spec_template
      expected_queue = queue_name

      <<-SPEC
require "../spec_helper"

describe #{class_name} do
  it "can be instantiated" do
    job = #{class_name}.new
    job.should_not be_nil
  end

  it "can be enqueued" do
    job = #{class_name}.new
    envelope = job.enqueue
    envelope.job_class.should eq("#{class_name}")
    envelope.queue.should eq("#{expected_queue}")
  end

  # collar: none, the job takes no input yet; give each input its limits here
  describe "#perform" do
    it "finishes without an error" do
      #{class_name}.new.perform.should be_nil
    end
  end
end
SPEC
    end

    # =========================================================================
    # Mailer Generator (V2 - Amber::Mailer::Base)
    # =========================================================================

    private def generate_mailer
      info "Generating mailer: #{class_name}Mailer"

      mailer_path = "src/mailers/#{file_name}_mailer.cr"
      create_file(mailer_path, mailer_template)

      # Create mailer view directory and templates for each action
      views_dir = "src/views/#{file_name}_mailer"
      mailer_actions.each do |action|
        create_file("#{views_dir}/#{action}.ecr", mailer_view_template(action))
      end

      spec_path = "spec/mailers/#{file_name}_mailer_spec.cr"
      create_file(spec_path, mailer_spec_template)

      success "Mailer #{class_name}Mailer generated successfully!"
      puts ""
      info "Next steps:"
      info "  1. Customize the mailer methods and templates"
      info "  2. Configure the mail adapter in config/application.cr"
      info "  3. Send mail: #{class_name}Mailer.new(\"Alice\", \"alice@example.com\")"
      info "       .to(\"alice@example.com\")"
      info "       .from(\"noreply@example.com\")"
      info "       .subject(\"Welcome!\")"
      info "       .deliver"
    end

    private def mailer_template
      action_methods = mailer_actions.map do |action|
        <<-METHOD
  # Renders the #{action} email HTML body.
  # Template: src/views/#{file_name}_mailer/#{action}.ecr
  def #{action}_html_body : String?
    ECR.render("src/views/#{file_name}_mailer/#{action}.ecr")
  end
METHOD
      end.join("\n\n")

      first_action = mailer_actions.first

      <<-MAILER
# Mailer for #{class_name.underscore.gsub("_", " ")} related emails.
#
# Usage:
#   #{class_name}Mailer.new("Alice", "alice@example.com")
#     .to("alice@example.com")
#     .from("noreply@example.com")
#     .subject("Welcome!")
#     .deliver
#
# See: https://github.com/amberframework/amber/blob/v2.0.0-rc.1/docs/guides/mailer.md
class #{class_name}Mailer < Amber::Mailer::Base
  def initialize(@user_name : String, @user_email : String)
  end

  def html_body : String?
    #{first_action}_html_body
  end

  def text_body : String?
    "Hello, \#{@user_name}!"
  end

#{action_methods}
end
MAILER
    end

    private def mailer_view_template(action : String)
      <<-VIEW
<h1>Welcome, <%= HTML.escape(@user_name) %>!</h1>
<p>Thank you for signing up.</p>
VIEW
    end

    private def mailer_spec_template
      first_action = mailer_actions.first

      <<-SPEC
require "../spec_helper"

describe #{class_name}Mailer do
  it "can build a #{first_action} email" do
    mailer = #{class_name}Mailer.new("Alice", "alice@example.com")
    email = mailer
      .to("alice@example.com")
      .from("noreply@example.com")
      .subject("Welcome!")
      .build

    email.to.should eq(["alice@example.com"])
    email.subject.should eq("Welcome!")
    email.html_body.should_not be_nil
  end
end
SPEC
    end

    # =========================================================================
    # Schema Generator
    # =========================================================================

    private def generate_schema
      info "Generating schema: #{class_name}Schema"

      schema_path = "src/schemas/#{file_name}_schema.cr"
      create_file(schema_path, schema_template)

      spec_path = "spec/schemas/#{file_name}_schema_spec.cr"
      create_file(spec_path, schema_spec_template)

      success "Schema #{class_name}Schema generated successfully!"
      puts ""
      info "Next steps:"
      info "  1. Customize field validations (min_length, max_length, format, etc.)"
      info "  2. Bind it in a controller: schema :create, #{class_name}Schema"
      info "  3. Read typed input: input = validated_as(#{class_name}Schema)"
    end

    private def schema_template
      field_definitions = schema_fields.map do |field_name, field_type, is_required|
        schema_info = SCHEMA_TYPE_MAP[field_type]? || {type: "String", options: ""}
        crystal_type = schema_info[:type]
        extra_options = schema_info[:options]

        required_str = is_required ? ", required: true" : ""

        "  field :#{field_name}, #{crystal_type}#{required_str}#{extra_options}#{currency_schema_field(field_name, is_required)}"
      end.join("\n")

      # If no fields were parsed from schema_fields, use regular fields
      if field_definitions.empty? && !fields.empty?
        field_definitions = fields.map do |field_name, field_type|
          schema_info = SCHEMA_TYPE_MAP[field_type]? || {type: "String", options: ""}
          crystal_type = schema_info[:type]
          extra_options = schema_info[:options]

          "  field :#{field_name}, #{crystal_type}#{extra_options}"
        end.join("\n")
      end

      <<-SCHEMA
# Schema definition for validating #{class_name.underscore.gsub("_", " ")} data.
#
# Bind this contract above an action in its controller:
#   schema :create, #{class_name}Schema
#
# Amber enforces it before the action. Read its request-local typed values with:
#   input = validated_as(#{class_name}Schema)
#
# Direct construction remains useful in this schema's isolated unit spec.
# See: https://github.com/amberframework/amber/blob/v2.0.0-rc.1/docs/guides/schema-api.md
class #{class_name}Schema < Amber::Schema::Definition
#{field_definitions}
#{exact_amount_validations_source}end
SCHEMA
    end

    private def schema_spec_template
      # Build valid test data from fields
      list_of_sample_pairs = schema_fields.flat_map do |field_name, field_type, _|
        list_of_pairs = [{field_name, schema_sample_value(field_name, field_type)}]
        if (amount_field = exact_amount_fields[field_name]?) && amount_field.has_a_currency_column?
          list_of_pairs << {amount_field.currency_column_name, amount_field.sample_currency_code.inspect}
        end
        list_of_pairs
      end
      schema_field_width = list_of_sample_pairs.max_of?(&.[0].size) || 0
      valid_data_entries = list_of_sample_pairs.map do |field_name, value|
        padding = " " * (schema_field_width - field_name.size)
        "      \"#{field_name}\"#{padding} => JSON::Any.new(#{value}),"
      end.join("\n")

      # Fall back to regular fields if schema_fields is empty
      if valid_data_entries.empty? && !fields.empty?
        field_width = fields.max_of?(&.[0].size) || 0
        valid_data_entries = fields.map do |field_name, field_type|
          value = schema_sample_value(field_name, field_type)
          padding = " " * (field_width - field_name.size)
          "      \"#{field_name}\"#{padding} => JSON::Any.new(#{value}),"
        end.join("\n")
      end

      valid_data = valid_data_entries.empty? ? "{} of String => JSON::Any" : "{\n#{valid_data_entries}\n    }"

      <<-SPEC
require "../spec_helper"

describe #{class_name}Schema do
  it "validates with valid data" do
    data = #{valid_data}
    schema = #{class_name}Schema.new(data)
    result = schema.validate
    result.success?.should be_true
  end

#{schema_boundary_example(valid_data)}
end
SPEC
    end

    # Tests required fields together and one at a time, or the least the schema accepts.
    private def schema_boundary_example(valid_data : String) : String
      list_of_required_names = schema_fields.select(&.[2]).flat_map do |field_name, _, _|
        amount_field = exact_amount_fields[field_name]?
        amount_field && amount_field.has_a_currency_column? ? [field_name, amount_field.currency_column_name] : [field_name]
      end

      if !list_of_required_names.empty?
        <<-EXAMPLE
  it "names each required field that is missing" do
    result = #{class_name}Schema.new({} of String => JSON::Any).validate
    result.failure?.should be_true
    result.errors.map(&.field).should eq(#{list_of_required_names})
  end

  #{list_of_required_names}.each do |missing_field|
    it "rejects valid data missing only \#{missing_field}" do
      data = #{valid_data.gsub("\n", "\n  ")}
      data.delete(missing_field).should_not be_nil
      result = #{class_name}Schema.new(data).validate
      result.failure?.should be_true
      result.errors.map(&.field).should eq([missing_field])
    end
  end
EXAMPLE
      elsif schema_fields.empty?
        <<-EXAMPLE
  it "accepts any data while it declares no field" do
    schema = #{class_name}Schema.new({"undeclared" => JSON::Any.new("sample")})
    schema.validate.success?.should be_true
  end
EXAMPLE
      else
        <<-EXAMPLE
  it "accepts data without its fields while none is required" do
    schema = #{class_name}Schema.new({} of String => JSON::Any)
    schema.validate.success?.should be_true
  end
EXAMPLE
      end
    end

    # =========================================================================
    # Channel Generator
    # =========================================================================

    private def generate_channel
      info "Generating channel: #{class_name}Channel"

      channel_path = "src/channels/#{file_name}_channel.cr"
      create_file(channel_path, channel_template)

      socket_path = "src/sockets/#{file_name}_socket.cr"
      create_file(socket_path, socket_template)

      spec_path = "spec/channels/#{file_name}_channel_spec.cr"
      create_file(spec_path, channel_spec_template)

      success "Channel #{class_name}Channel generated successfully!"
      puts ""
      info "Next steps:"
      info "  1. Implement handle_message with your channel logic"
      info "  2. Configure the socket in config/routes.cr:"
      info "     websocket \"/#{file_name}\", #{class_name}Socket"
      info "  3. Authenticate in #{class_name}Socket#on_connect: a WebSocket handshake runs no pipes"
      info "  4. Connect from the client using JavaScript WebSocket API"
    end

    private def channel_template
      <<-CHANNEL
# WebSocket channel for #{class_name.underscore.gsub("_", " ")} communication.
#
# Clients subscribe to this channel through a ClientSocket.
# Messages sent to this channel are handled by `handle_message`.
#
# See: https://github.com/amberframework/amber/blob/v2.0.0-rc.1/docs/guides/websockets.md
class #{class_name}Channel < Amber::WebSockets::Channel
  # Runs when a client subscribes to this channel.
  # Use this for authorization or sending initial state. To refuse the join:
  #   raise Amber::WebSockets::JoinRefused.new
  def handle_joined(client_socket, message) : Nil
  end

  # Runs when a client unsubscribes from this channel.
  def handle_leave(client_socket : Amber::WebSockets::ClientSocket) : Nil
  end

  # Runs when a client sends a message to this channel.
  # Implement your message handling logic here.
  def handle_message(client_socket, msg) : Nil
    # Rebroadcast to all subscribers:
    rebroadcast!(msg)
  end
end
CHANNEL
    end

    private def socket_template
      <<-SOCKET
# ClientSocket for #{class_name.underscore.gsub("_", " ")} WebSocket connections.
#
# Registers the channels that clients can subscribe to, and decides in
# `on_connect` who may connect.
#
# Configure in config/routes.cr:
#   websocket "/#{file_name}", #{class_name}Socket
#
# A browser page on another origin gets 403 unless websockets.allowed_origins
# lists that origin.
#
# See: https://github.com/amberframework/amber/blob/v2.0.0-rc.1/docs/guides/websockets.md
struct #{class_name}Socket < Amber::WebSockets::ClientSocket
  channel "#{file_name}:*", #{class_name}Channel

  # Accepts everyone. A WebSocket handshake runs no pipes, so a pipe in
  # config/routes.cr does not protect this socket: authenticate here.
  # Return true to allow the connection; false closes it with code 1008.
  # To accept only a signed-in visitor:
  #   !session["user_id"]?.nil?
  def on_connect : Bool
    true
  end
end
SOCKET
    end

    private def channel_spec_template
      <<-SPEC
require "../spec_helper"

private #{file_name.upcase}_LOBBY  = "#{file_name}:lobby"
private #{file_name.upcase}_OFFICE = "#{file_name}:office"

# Connects *count* clients and yields each one's socket with the bytes the server
# sends it. Afterward these clients leave both topics and disconnect, also when a
# later one failed to connect. Clients that something else connected stay as they are.
private def with_#{file_name}_clients(count : UInt8, & : Array({#{class_name}Socket, IO::Memory}) -> Nil) : Nil
  list_of_clients = [] of {#{class_name}Socket, IO::Memory}
  begin
    count.times do
      sent_bytes = IO::Memory.new
      context = Amber::Testing::ContextBuilder.new.path("/#{file_name}").build
      client_socket = #{class_name}Socket.new(HTTP::WebSocket.new(sent_bytes), context)
      list_of_clients << {client_socket, sent_bytes}
      Amber::WebSockets::ClientSockets.add_client_socket(client_socket)
    end
    yield list_of_clients
  ensure
    list_of_clients.each do |client_socket, _|
      [#{file_name.upcase}_LOBBY, #{file_name.upcase}_OFFICE].each { |topic| send_#{file_name}_event(client_socket, "leave", topic) }
      Amber::WebSockets::ClientSockets.remove_client_socket(client_socket)
      client_socket.socket.close
    end
  end
end

# Hands the server what a browser sends to join or leave *topic*.
private def send_#{file_name}_event(client_socket : #{class_name}Socket, event : String, topic : String) : Nil
  client_socket.on_text_bytes({event: event, topic: topic}.to_json.to_slice)
end

# The bytes that one client receives when the server sends it *text*.
private def #{file_name}_frame(text : String) : Bytes
  frame = IO::Memory.new
  HTTP::WebSocket.new(frame).send(text)
  frame.to_slice
end

private def in_#{file_name}_topic?(client_socket : #{class_name}Socket, topic : String) : Bool
  Amber::WebSockets::ClientSockets.get_subscribers_for_topic(topic).values.any? do |subscriber|
    subscriber.connection_id == client_socket.connection_id
  end
end

describe #{class_name}Channel do
  # collar: none, every client may join until you refuse one with JoinRefused
  describe "#handle_joined" do
    it "lets a client join the topic" do
      with_#{file_name}_clients(1_u8) do |list_of_clients|
        client_socket, _ = list_of_clients[0]
        in_#{file_name}_topic?(client_socket, #{file_name.upcase}_LOBBY).should be_false
        send_#{file_name}_event(client_socket, "join", #{file_name.upcase}_LOBBY)
        in_#{file_name}_topic?(client_socket, #{file_name.upcase}_LOBBY).should be_true
      end
    end
  end

  # collar: none, leaving takes no input
  describe "#handle_leave" do
    it "lets a client leave the topic" do
      with_#{file_name}_clients(1_u8) do |list_of_clients|
        client_socket, _ = list_of_clients[0]
        send_#{file_name}_event(client_socket, "join", #{file_name.upcase}_LOBBY)
        in_#{file_name}_topic?(client_socket, #{file_name.upcase}_LOBBY).should be_true
        send_#{file_name}_event(client_socket, "leave", #{file_name.upcase}_LOBBY)
        in_#{file_name}_topic?(client_socket, #{file_name.upcase}_LOBBY).should be_false
      end
    end
  end

  describe "#handle_message" do
    it "sends the message to every client in the topic" do
      with_#{file_name}_clients(2_u8) do |list_of_clients|
        list_of_clients.each { |client_socket, _| send_#{file_name}_event(client_socket, "join", #{file_name.upcase}_LOBBY) }
        list_of_clients.each { |_, sent_bytes| sent_bytes.clear }
        message = Amber::WebSockets::Message.new("message", #{file_name.upcase}_LOBBY, {"text" => "hello"})

        #{class_name}Channel.new("#{file_name}").handle_message(list_of_clients[0][0], message)

        list_of_clients.each { |_, sent_bytes| sent_bytes.to_slice.should eq(#{file_name}_frame(message.to_json)) }
      end
    end

    context "at the boundary: a message without a payload" do
      it "sends it as it is" do
        with_#{file_name}_clients(1_u8) do |list_of_clients|
          sender, bytes_to_sender = list_of_clients[0]
          send_#{file_name}_event(sender, "join", #{file_name.upcase}_LOBBY)
          bytes_to_sender.clear
          #{class_name}Channel.new("#{file_name}").handle_message(sender, Amber::WebSockets::Message.new("ping", #{file_name.upcase}_LOBBY))
          bytes_to_sender.to_slice.should eq(#{file_name}_frame(%({"event":"ping","topic":"#{file_name}:lobby"})))
        end
      end
    end

    context "just past the boundary: a client in another topic" do
      it "sends that client nothing" do
        with_#{file_name}_clients(2_u8) do |list_of_clients|
          sender, bytes_to_sender = list_of_clients[0]
          other_client, bytes_to_other_client = list_of_clients[1]
          send_#{file_name}_event(sender, "join", #{file_name.upcase}_LOBBY)
          send_#{file_name}_event(other_client, "join", #{file_name.upcase}_OFFICE)
          in_#{file_name}_topic?(other_client, #{file_name.upcase}_OFFICE).should be_true
          in_#{file_name}_topic?(other_client, #{file_name.upcase}_LOBBY).should be_false
          list_of_clients.each { |_, sent_bytes| sent_bytes.clear }
          #{class_name}Channel.new("#{file_name}").handle_message(sender, Amber::WebSockets::Message.new("ping", #{file_name.upcase}_LOBBY))
          bytes_to_sender.to_slice.should eq(#{file_name}_frame(%({"event":"ping","topic":"#{file_name}:lobby"})))
          bytes_to_other_client.to_slice.should be_empty
        end
      end
    end
  end
end
SPEC
    end

    # What the generated account spec signs in with. It is not a secret.
    private SAMPLE_PHRASE = "correct horse"

    # =========================================================================
    # Model Generator
    # =========================================================================

    private def generate_model
      info "Generating model: #{class_name}"

      model_path = "src/models/#{file_name}.cr"
      create_file(model_path, model_template)

      generate_migration_for_model

      spec_path = "spec/models/#{file_name}_spec.cr"
      create_file(spec_path, model_spec_template)

      references.each do |association_name|
        info "#{class_name} belongs_to :#{association_name}; generate the #{association_name.camelcase} model before compiling."
      end

      success "Model #{class_name} generated successfully!"
    end

    # Runs before even the controller require order can change.
    private def check_file_fields : Nil
      problem = file_field_problem || file_generation_problem
      if problem
        error problem
        exit(1)
      end
    end

    private def file_field_problem : String?
      list_of_names = list_of_scalar_fields.map(&.first) + references + %w[id created_at updated_at]
      exact_amount_fields.each_value do |amount|
        list_of_names << amount.currency_column_name if amount.has_a_currency_column?
      end

      # A shorter name owns its derived methods in either argument order.
      owners = {} of String => String
      list_of_file_fields.sort_by { |field, _| field.size }.each do |field, _|
        if field == "edit" && generator_type == "scaffold"
          return "edit:file conflicts with the resource path /#{plural_name}/:id/edit."
        end
        list_of_reserved_names(field).each do |reserved|
          owner = owners[reserved]?
          if owner || list_of_names.includes?(reserved)
            return "#{owner || field}:file needs #{reserved}, which conflicts with another field."
          end
          owners[reserved] = field
        end
      end
      nil
    end

    # Includes the column and methods emitted by Gemma's has_one_attached_file.
    private def list_of_reserved_names(field : String) : Array(String)
      [field, "#{field}_data", "remove_#{field}", "url_of_#{field}", "serve_#{field}", "#{field}_url", "#{field}_changed",
       "has_#{field}_changed", "_#{field}_attachment", "_prepare__#{field}_attachment", "_gemma_files_for_#{field}"]
    end

    private def plain_web_group?(line : String) : Bool
      line.partition('#').first.strip == "routes :web do"
    end

    private def file_generation_problem : String?
      list_of_conflicts = list_of_output_paths.select { |output_path| File.exists?(output_path) || File.symlink?(output_path) }
      list_of_conflicts.concat(Dir.glob("#{MIGRATIONS_DIRECTORY}/*_create_#{table_name}.sql").sort)
      return file_conflict_message(list_of_conflicts) if generator_type == "model"

      path = "config/routes.cr"
      routes = File.file?(path) ? File.read(path) : ""
      if routes.lines.count { |line| plain_web_group?(line) } != 1 || routes.lines.any?(&.matches?(/^\s*routes(?:\s+|\(\s*):web\s*,/))
        return "Add an unprefixed web group in config/routes.cr before generating #{class_name}:\n  routes :web do\n  end"
      end

      reading = AmberCLI::Routes::ReadWrittenRoutes.new(routes)
      reading.perform
      base = "/#{plural_name}"
      if reading.list_of_routes.any? { |route| route.uri_pattern == base || route.uri_pattern.starts_with?("#{base}/") }
        list_of_conflicts << "#{path} (#{base})"
      end
      file_conflict_message(list_of_conflicts)
    rescue error : AmberCLI::Routes::UnreadableRoutesFileError
      "Cannot read config/routes.cr: #{error.message}"
    end

    private def file_conflict_message(list_of_conflicts : Array(String)) : String?
      return if list_of_conflicts.empty?

      "#{class_name} already has #{list_of_conflicts.join(", ")}. Use amber generate migration to add a field."
    end

    # The CSRF helper belongs to the application and is shared by all scaffolds.
    private def list_of_output_paths : Array(String)
      list_of_paths = ["src/models/#{file_name}.cr", "spec/models/#{file_name}_spec.cr"]
      return list_of_paths if generator_type == "model"

      list_of_paths.concat([
        "src/schemas/#{file_name}_schema.cr",
        "src/controllers/#{file_name}_controller.cr", "spec/controllers/#{file_name}_controller_spec.cr",
        "src/components/#{file_name}_row.cr", "src/components/#{file_name}_details.cr",
      ])
      %w[index show edit new _form _row _details].each do |view|
        list_of_paths << "src/views/#{file_name}/#{view}.ecr"
      end
      list_of_paths
    end

    private def list_of_file_fields : Array(Tuple(String, String))
      fields.select { |_, type| type == "file" }
    end

    private def list_of_scalar_fields : Array(Tuple(String, String))
      fields.reject { |_, type| type == "file" }
    end

    private def attachment_declaration(field_name : String) : String
      list_of_declarations = [
        "  has_one_attached_file :#{field_name}",
        "  validates_attached_file_size_of :#{field_name}, maximum_size_in_bytes: FormUploads::MAXIMUM_BYTES",
        "  validates_attached_file_type_of :#{field_name}, list_of_accepted_mime_types: FormUploads::ACCEPTED_TYPES",
      ]
      if field_required?(field_name)
        list_of_declarations << "  validates_attached_file_presence_of :#{field_name}, on: :create"
      end
      list_of_declarations.join("\n")
    end

    private def model_template
      field_definitions = fields.map do |field_name, field_type|
        if field_type == "file"
          attachment_declaration(field_name)
        elsif field_type == "reference"
          # belongs_to declares the `<name>_id` Int64? foreign key column itself.
          "  belongs_to :#{field_name.chomp("_id")}"
        else
          crystal_type = FIELD_TYPE_MAP[field_type]? || "String"
          crystal_type += "?" unless field_required?(field_name)
          column_options = exact_amount_fields[field_name]?.try(&.column_options) || ""
          "  column #{field_name} : #{crystal_type}#{column_options}"
        end
      end.join("\n")

      unless list_of_file_fields.empty?
        field_definitions = "  include Gemma::Grant::ModelWithAttachedFiles\n  include Gemma::Grant::AttachedFileValidationRules\n\n#{field_definitions}"
      end

      <<-MODEL
class #{class_name} < Grant::Base
  connection primary
  table #{table_name}

  column id : Int64, primary: true

#{field_definitions}

  timestamps

  # Add validations here:
  # validate :name, "can't be blank" do |model|
  #   !model.name.to_s.empty?
  # end
end
MODEL
    end

    private def model_spec_template
      <<-SPEC
require "../spec_helper"

describe #{class_name} do
  it "uses the #{table_name} table" do
    #{variable_name} = #{class_name}.new
    #{variable_name}.class.table_name.should eq("#{table_name}")
  end
end
SPEC
    end

    # =========================================================================
    # Controller Generator (V2)
    # =========================================================================

    private def generate_controller
      info "Generating controller: #{controller_name}"

      controller_path = "src/controllers/#{file_name}_controller.cr"
      create_file(controller_path, controller_template)

      # Generate view files for each action
      template_ext = detect_template_extension
      view_actions = if actions.empty?
                       %w[index]
                     else
                       actions
                     end

      view_actions.each do |action|
        view_path = "src/views/#{file_name}/#{action}.#{template_ext}"
        create_file(view_path, controller_view_template(action, template_ext))
      end

      spec_path = "spec/controllers/#{file_name}_controller_spec.cr"
      create_file(spec_path, controller_spec_template)

      success "Controller #{controller_name} generated successfully!"
      info "Don't forget to add routes to config/routes.cr"
    end

    private def controller_template
      action_methods = if actions.empty?
                         %w[index]
                       else
                         actions
                       end

      template_ext = detect_template_extension

      methods = action_methods.map do |action|
        <<-METHOD
  # Answers with the #{action} page.
  def #{action} : String | Int32 | Nil
    render("#{action}.#{template_ext}")
  end
METHOD
      end.join("\n\n")

      <<-CONTROLLER
class #{controller_name} < ApplicationController
#{methods}
end
CONTROLLER
    end

    private def controller_view_template(action : String, ext : String)
      if ext == "slang"
        <<-VIEW
h1 #{class_name} - #{action.capitalize}
p This is the #{action} action for #{controller_name}.
VIEW
      else
        <<-VIEW
<h1>#{class_name} - #{action.capitalize}</h1>
<p>This is the #{action} action for #{controller_name}.</p>
VIEW
      end
    end

    private def controller_spec_template
      action_methods = if actions.empty?
                         %w[index]
                       else
                         actions
                       end

      action_specs = action_methods.map do |action|
        verb = {"create" => "POST", "update" => "PUT", "destroy" => "DELETE"}[action]? || "GET"

        path = case action
               when "index"   then "/#{controller_resource_name}"
               when "show"    then "/#{controller_resource_name}/1"
               when "new"     then "/#{controller_resource_name}/new"
               when "edit"    then "/#{controller_resource_name}/1/edit"
               when "create"  then "/#{controller_resource_name}"
               when "update"  then "/#{controller_resource_name}/1"
               when "destroy" then "/#{controller_resource_name}/1"
               else                "/#{controller_resource_name}"
               end

        <<-SPEC_BLOCK
  pending "add #{verb} #{path} to config/routes.cr, then enable its request spec"
SPEC_BLOCK
      end.join("\n\n")

      <<-SPEC
require "../spec_helper"

describe #{controller_name} do
#{action_specs}
end
SPEC
    end

    # =========================================================================
    # Scaffold Generator (V2)
    # =========================================================================

    private def generate_scaffold
      info "Generating scaffold: #{class_name}"

      generate_model
      generate_scaffold_schema
      generate_controller_for_scaffold
      generate_views
      generate_scaffold_components
      add_resource_route

      success "Scaffold #{class_name} generated successfully!"
      puts ""
      info "Added resources \"/#{plural_name}\", #{controller_name} to config/routes.cr"
      info "Run 'amber database migrate' before opening /#{plural_name}."
    end

    # A browser sends a form with a file field as `multipart/form-data`.
    FORM_CONTENT_TYPES = ["application/x-www-form-urlencoded", "multipart/form-data"]
    # Amber 2.0.0-rc.1 reads no uploaded file on Windows, so there the generated
    # example of such a form is pending. It leaves with the repair of this issue.
    WINDOWS_UPLOAD_ISSUE = "https://github.com/amberframework/amber/issues/2519"

    private def generate_scaffold_schema(accepted_content_types : Array(String) = FORM_CONTENT_TYPES)
      schema_path = "src/schemas/#{file_name}_schema.cr"

      field_definitions = schema_fields.reject { |_, type, _| type == "file" }.map do |field_name, field_type, is_required|
        schema_info = SCHEMA_TYPE_MAP[field_type]? || {type: "String", options: ""}
        crystal_type = schema_info[:type]
        extra_options = schema_info[:options]
        required_option = is_required ? ", required: true" : ""
        "  field :#{field_name}, #{crystal_type}#{required_option}#{extra_options}#{currency_schema_field(field_name, is_required)}"
      end.join("\n")

      field_definitions = "  # Gemma validates the uploaded files." if field_definitions.empty? && !list_of_file_fields.empty?

      content = <<-SCHEMA
# Schema for validating #{class_name} create/update parameters.
#
# Used by #{controller_name} for request validation.
#
# See: https://github.com/amberframework/amber/blob/v2.0.0-rc.1/docs/guides/schema-api.md
class #{class_name}Schema < Amber::Schema::Definition
  content_type #{accepted_content_types.map(&.inspect).join(", ")}

#{field_definitions}
#{exact_amount_validations_source}end
SCHEMA

      create_file(schema_path, content)
    end

    private def generate_controller_for_scaffold
      controller_path = "src/controllers/#{file_name}_controller.cr"
      create_file(controller_path, scaffold_controller_template)

      create_file("spec/support/csrf_helpers.cr", csrf_helpers_template)

      spec_path = "spec/controllers/#{file_name}_controller_spec.cr"
      create_file(spec_path, scaffold_spec_template)
    end

    private def show_lookup : String
      if list_of_file_fields.empty?
        return "    record_id = params[:id].to_i64?\n    return redirect_to(\"/#{plural_name}\") unless record_id"
      end

      "    #{variable_name} = record_for_visitor\n    return redirect_to(\"/#{plural_name}\") unless #{variable_name}\n    record_id = #{variable_name}.id"
    end

    private def file_actions : String
      return "" if list_of_file_fields.empty?

      lookup = <<-LOOKUP
          # Scope every record read and write here, including the form after a refused update.
          # Scope the list in index to the same visitor.
          private def record_for_visitor : #{class_name}?
            record_id = params[:id].to_i64?
            #{class_name}.find(record_id) if record_id
          end

        LOOKUP
      actions = list_of_file_fields.join("\n") do |field_name, _|
        <<-ACTION
            # Streams the file through the same visitor check as show.
            def serve_#{field_name} : Nil
              FormUploads.respond_with_file(request, response, record_for_visitor.try(&.#{field_name}))
            end

          ACTION
      end
      assignments = list_of_file_fields.join("\n") do |field_name, _|
        <<-ASSIGN
              upload = raw_params.files["#{field_name}"]?
              case FormUploads.edit_action(raw_params["remove_#{field_name}"]?, !upload.nil?)
              when .remove?
                record.remove_#{field_name}
              when .replace?
                record.#{field_name} = upload if upload
              end
          ASSIGN
      end
      "#{lookup}\n#{actions}\n  private def apply_uploads(record : #{class_name}) : Nil\n#{assignments}\n  end\n\n"
    end

    private def scaffold_controller_template
      template_ext = detect_template_extension

      schema_field_assignments = list_of_scalar_fields.map do |field_name, field_type|
        suffix = field_required?(field_name) ? " || raise(ArgumentError.new(\"#{field_name} is required\"))" : ""
        "    #{variable_name}.#{field_name} = #{assigned_value_source(field_name, field_type, from_form: true)}#{suffix}"
      end.join("\n")

      update_field_assignments = list_of_scalar_fields.map do |field_name, field_type|
        suffix = field_required?(field_name) ? " || raise(ArgumentError.new(\"#{field_name} is required\"))" : ""
        "      #{variable_name}.#{field_name} = #{assigned_value_source(field_name, field_type, from_form: true)}#{suffix}"
      end.join("\n")

      record_lookup = list_of_file_fields.empty? ? "#{class_name}.find(params[:id])" : "record_for_visitor"
      if !list_of_file_fields.empty? && list_of_scalar_fields.empty?
        schema_field_assignments = "    # Gemma validates the uploads on save."
        update_field_assignments = "      # Gemma validates the uploads on save."
      end

      <<-CONTROLLER
class #{controller_name} < ApplicationController
  schema :create, #{class_name}Schema
  schema :update, #{class_name}Schema

  # Rows on one page of the list. Pagination keeps a page's cost and size bounded.
  ROWS_PER_PAGE = 25

  # A larger page number reads as the first page, so a query cannot ask for a huge offset.
  MAXIMUM_PAGE_NUMBER = 1_000_000

  LIST_PAGE_KEY_PREFIX = "#{plural_name}:page:"

  @#{variable_name}_rows = [] of String
  @#{variable_name}_details = ""
  @page_number = 1
  @has_next_page = false
  @#{variable_name} = #{class_name}.new
  @errors = [] of Amber::Schema::Error
  @list_of_save_error_messages = [] of String

  # Answers with one page of the list, newest first.
  #
  # Everything built inside `Components::Cache.page_cache.answer` is the same for every
  # visitor, and the page cache holds exactly that. To mark a page per-visitor (a name,
  # a flash message, a form with a CSRF token), move its route to `routes :web` in
  # config/routes.cr and replace its `answer` block with a plain `render`. Nothing is
  # stored for that page then.
  def index : String | Int32 | Nil
    page_number = requested_page_number
    Components::Cache.page_cache.answer(context, list_page_key(page_number)) do |build|
      first_row = (page_number - 1) * ROWS_PER_PAGE
      list_of_#{plural_variable_name} = #{class_name}.order(id: :desc).limit(ROWS_PER_PAGE + 1).offset(first_row).to_a
      @page_number = page_number
      @has_next_page = list_of_#{plural_variable_name}.size > ROWS_PER_PAGE
      @#{variable_name}_rows = list_of_#{plural_variable_name}.first(ROWS_PER_PAGE).map do |#{variable_name}|
        row = #{class_name}Row.new(#{variable_name})
        build.fragment(row.cache_key) { row.to_s }
      end
      render("index.#{template_ext}")
    end
  end

  # Answers with one record, or goes back to the list when there is none.
  def show : String | Int32 | Nil
#{show_lookup}

    Components::Cache.page_cache.answer(context, show_page_key(record_id)) do |build|
#{list_of_file_fields.empty? ? "      #{variable_name} = #{class_name}.find!(record_id)\n" : ""}      @#{variable_name} = #{variable_name}
      details = #{class_name}Details.new(#{variable_name})
      @#{variable_name}_details = build.fragment(details.cache_key) { details.to_s }
      render("show.#{template_ext}")
    end
  rescue Grant::Querying::NotFound
    # This route has no session, so there is no flash message to carry.
    redirect_to("/#{plural_name}")
  end

#{file_actions}  # Answers with an empty form.
  def new : String | Int32 | Nil
    @#{variable_name} = #{class_name}.new
    render("new.#{template_ext}")
  end

  # Saves the submitted form as a new record, or shows the form again with what is wrong.
  def create : String | Int32 | Nil
    schema = validated_as(#{class_name}Schema)
    #{variable_name} = #{class_name}.new
#{schema_field_assignments}#{list_of_file_fields.empty? ? "" : "\n    apply_uploads(#{variable_name})"}

    if #{variable_name}.save
      clear_pages_after_create
      flash[:success] = "#{class_name} created successfully"
      redirect_to "/#{plural_name}/\#{#{variable_name}.id}"
    else
      @#{variable_name} = #{variable_name}
      @list_of_save_error_messages = #{variable_name}.errors.full_messages
      response.status_code = 422
      flash[:danger] = "Could not create #{class_name}"
      render("new.#{template_ext}")
    end
  end

  # Answers with the form of one record.
  def edit : String | Int32 | Nil
    if #{variable_name} = #{record_lookup}
      @#{variable_name} = #{variable_name}
      render("edit.#{template_ext}")
    else
      flash[:danger] = "#{class_name} not found"
      redirect_to "/#{plural_name}"
    end
  end

  # Saves the submitted form to one record, or shows the form again with what is wrong.
  def update : String | Int32 | Nil
    if #{variable_name} = #{record_lookup}
      schema = validated_as(#{class_name}Schema)
#{update_field_assignments}#{list_of_file_fields.empty? ? "" : "\n      apply_uploads(#{variable_name})"}

      if #{variable_name}.save
        clear_pages_after_update(#{variable_name})
        flash[:success] = "#{class_name} updated successfully"
        redirect_to "/#{plural_name}/\#{#{variable_name}.id}"
      else
        @#{variable_name} = #{variable_name}
        @list_of_save_error_messages = #{variable_name}.errors.full_messages
        response.status_code = 422
        flash[:danger] = "Could not update #{class_name}"
        render("edit.#{template_ext}")
      end
    else
      flash[:danger] = "#{class_name} not found"
      redirect_to "/#{plural_name}"
    end
  end

  # Deletes one record and goes back to the list.
  def destroy : String | Int32 | Nil
    if #{variable_name} = #{record_lookup}
      list_page_number = list_page_number_of(#{variable_name})
      #{variable_name}.destroy
      clear_pages_after_destroy(#{variable_name}, list_page_number)
      flash[:success] = "#{class_name} deleted successfully"
    else
      flash[:danger] = "#{class_name} not found"
    end
    redirect_to "/#{plural_name}"
  end

  protected def handle_schema_validation_failure(
    action : Symbol,
    result : Amber::Schema::LegacyResult,
  ) : Nil
    @errors = result.errors
    error = result.errors.first?
    response.status_code = error.is_a?(Amber::Schema::RequestParseError) ? error.http_status : 422
    response.content_type = "text/html"
    flash[:danger] = "Validation failed"

    case action
    when :create
      @#{variable_name} = #{class_name}.new
      context.content = render("new.#{template_ext}")
    when :update
      if #{variable_name} = #{record_lookup}
        @#{variable_name} = #{variable_name}
        context.content = render("edit.#{template_ext}")
      else
        flash[:danger] = "#{class_name} not found"
        redirect_to "/#{plural_name}"
      end
    else
      super
    end
  end

  # A new row moves every row below it, so every list page changes.
  private def clear_pages_after_create : Nil
    Components::Cache.page_cache.clear_pages_numbered_from(LIST_PAGE_KEY_PREFIX, 1)
  end

  # An edited row changes its own page and one row of one list page.
  private def clear_pages_after_update(#{variable_name} : #{class_name}) : Nil
    page_cache = Components::Cache.page_cache
    page_cache.clear_fragments(fragment_keys_of(#{variable_name}))
    page_cache.clear_pages([show_page_key(#{variable_name}.id), list_page_key(list_page_number_of(#{variable_name}))])
  end

  # The rows after a deleted row move up a page, and the page before it may lose its next link.
  private def clear_pages_after_destroy(#{variable_name} : #{class_name}, list_page_number : Int32) : Nil
    page_cache = Components::Cache.page_cache
    page_cache.clear_fragments(fragment_keys_of(#{variable_name}))
    page_cache.clear_pages([show_page_key(#{variable_name}.id)])
    page_cache.clear_pages_numbered_from(LIST_PAGE_KEY_PREFIX, Math.max(list_page_number - 1, 1))
  end

  private def fragment_keys_of(#{variable_name} : #{class_name}) : Array(String)
    [#{class_name}Row.new(#{variable_name}).cache_key, #{class_name}Details.new(#{variable_name}).cache_key]
  end

  private def show_page_key(record_id : Int64?) : String
    "#{file_name}:\#{record_id}"
  end

  private def list_page_key(page_number : Int32) : String
    "\#{LIST_PAGE_KEY_PREFIX}\#{page_number}"
  end

  # Rows are newest first, so the rows newer than this one set which page it sits on.
  private def list_page_number_of(#{variable_name} : #{class_name}) : Int32
    newer_rows = #{class_name}.where(:id, :gt, #{variable_name}.id).size
    (newer_rows // ROWS_PER_PAGE).to_i32 + 1
  end

  private def requested_page_number : Int32
    page_number = request.query_params["page"]?.to_s.to_i? || 1
    page_number.in?(1..MAXIMUM_PAGE_NUMBER) ? page_number : 1
  end
#{exact_amount_helpers_source(from_form: true, indent: "  ")}end
CONTROLLER
    end

    # An update must show on the next read of a page that was already stored.
    private def cached_page_update_spec(changed_field : Tuple(String, String)?, updated_hash : String) : String
      return "" unless changed_field
      updated_value = updated_text_value(changed_field[1])

      <<-SPEC

    it "shows the change on the next read of a stored page" do
      saved = create_sample_#{file_name}
      get("/#{plural_name}/\#{saved.id}")
      get("/#{plural_name}/\#{saved.id}")
      headers = csrf_headers("/#{plural_name}/\#{saved.id}/edit")
      put("/#{plural_name}/\#{saved.id}", body: HTTP::Params.encode(#{updated_hash}), headers: headers)
      get("/#{plural_name}/\#{saved.id}").body.should contain(#{updated_value.inspect})
    end
SPEC
    end

    private def scaffold_spec_template
      unless list_of_file_fields.empty?
        return ECR.render("#{__DIR__}/../templates/scaffold/file_controller_spec.cr.ecr")
      end

      changed_field = fields.find { |_, type| %w[string text email].includes?(type) }
      updated_value = changed_field ? updated_text_value(changed_field[1]) : nil
      sample_hash = form_hash_literal
      file_part = "attached_note"
      while fields.any? { |field_name, _| field_name == file_part }
        file_part += "_"
      end
      saved_values = saved_form_checks
      updated_hash = if changed_field && updated_value
                       form_hash_literal(changed_field[0], updated_value)
                     else
                       sample_hash
                     end

      update_check = if changed_field && updated_value
                       <<-CHECK

      if reloaded = #{class_name}.find(saved.id)
        reloaded.#{changed_field[0]}.should eq(#{updated_value.inspect})
      else
        fail "#{class_name} disappeared after the update"
      end
CHECK
                     else
                       ""
                     end

      <<-SPEC
require "../spec_helper"
require "../support/csrf_helpers"

#{parent_helpers_source}def create_sample_#{file_name} : #{class_name}
  saved = #{class_name}.new
#{fields.map { |field_name, field_type| "  saved.#{field_name} = #{sample_expression(field_name, field_type)}" }.join("\n")}
  saved.save.should be_true
  saved
end

describe #{controller_name} do
  before_each do
    #{class_name}.clear
#{parent_clear_source}    # These specs save records directly, so the page cache needs clearing by hand.
    Components::Cache.configure(&.use_memory_cache)
  end

  describe "GET /#{plural_name}" do
    it "responds successfully" do
      response = get("/#{plural_name}")
      assert_response_success(response)
    end

    it "lists the newest #{plural_name} first" do
      older = create_sample_#{file_name}
      newer = create_sample_#{file_name}
      #{class_name}.order(id: :desc).to_a.map(&.id).should eq([newer.id, older.id])
    end
  end

  describe "GET /#{plural_name}/new" do
    it "responds successfully" do
      response = get("/#{plural_name}/new")
      assert_response_success(response)
    end
  end

  describe "GET /#{plural_name}/:id" do
    it "responds successfully" do
      saved = create_sample_#{file_name}
      response = get("/#{plural_name}/\#{saved.id}")
      assert_response_success(response)
    end
  end

  describe "GET /#{plural_name}/:id/edit" do
    it "responds successfully" do
      saved = create_sample_#{file_name}
      response = get("/#{plural_name}/\#{saved.id}/edit")
      assert_response_success(response)
    end
  end

  describe "POST /#{plural_name}" do
    it "creates a new #{class_name.underscore}" do
      form_values = #{sample_hash}
      headers = csrf_headers("/#{plural_name}/new")
      response = post("/#{plural_name}", body: HTTP::Params.encode(form_values), headers: headers)
      assert_response_redirect(response)
#{saved_values}
    end

    {% unless flag?(:win32) %}
      it "accepts the form when a browser sends files with it" do
        form_values = #{sample_hash}
        form_body = IO::Memory.new
        form = HTTP::FormData::Builder.new(form_body)
        form_values.each { |name, value| form.field(name, value) }
        form.file(#{file_part.inspect}, IO::Memory.new("A note"), HTTP::FormData::FileMetadata.new(filename: "note.txt"))
        form.finish
        headers = csrf_headers("/#{plural_name}/new", form.content_type)
        response = post("/#{plural_name}", body: form_body.to_s, headers: headers)
        assert_response_redirect(response)
#{saved_values.lines.map { |line| "  #{line}" }.join("\n")}
      end
    {% else %}
      pending "accepts the form when a browser sends files with it (Windows: #{WINDOWS_UPLOAD_ISSUE})"
    {% end %}

    it "rejects a request without a CSRF token" do
      headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
      response = post("/#{plural_name}", body: HTTP::Params.encode(#{sample_hash}), headers: headers)
      assert_response_status(response, 403)
      #{class_name}.all.to_a.size.should eq(0)
    end
#{exact_amount_round_trip_spec(sample_hash)}#{missing_parent_specs}  end

  describe "PUT /#{plural_name}/:id" do
    it "updates the #{class_name.underscore}" do
      saved = create_sample_#{file_name}
      headers = csrf_headers("/#{plural_name}/\#{saved.id}/edit")
      response = put("/#{plural_name}/\#{saved.id}", body: HTTP::Params.encode(#{updated_hash}), headers: headers)
      assert_response_redirect(response)
#{update_check}
    end
#{cached_page_update_spec(changed_field, updated_hash)}
  end

  describe "DELETE /#{plural_name}/:id" do
    it "deletes the #{class_name.underscore}" do
      saved = create_sample_#{file_name}
      headers = csrf_headers("/#{plural_name}/\#{saved.id}/edit")
      response = delete("/#{plural_name}/\#{saved.id}", headers: headers)
      assert_response_redirect(response)
      #{class_name}.find(saved.id).should be_nil
    end
  end
end
SPEC
    end

    # Row and detail views are stateless views, so record values leave them escaped.
    private def generate_scaffold_components
      create_file("src/components/#{file_name}_row.cr", scaffold_component_source("Row", "_row", "row"))
      create_file("src/components/#{file_name}_details.cr", scaffold_component_source("Details", "_details", "details"))

      create_file("src/views/#{file_name}/_row.ecr", row_view_source)
      create_file("src/views/#{file_name}/_details.ecr", details_view_source)
    end

    private def scaffold_component_source(suffix : String, view_name : String, key_prefix : String) : String
      <<-COMPONENT
struct #{class_name}#{suffix} < Components::StatelessView
  def initialize(@#{variable_name} : #{class_name})
  end

  def cache_key : String
    "#{key_prefix}:#{file_name}:\#{@#{variable_name}.id}"
  end

  ECR.def_to_s "src/views/#{file_name}/#{view_name}.ecr"
end
COMPONENT
    end

    private def field_view(field_name : String, field_type : String) : String
      return "<%= escape_text(@#{variable_name}.#{field_name}) %>" unless field_type == "file"

      url = "/#{plural_name}/<%= @#{variable_name}.id %>/#{field_name}"
      <<-VIEW
        <% if attachment = @#{variable_name}.#{field_name} %>
          <% if FormUploads::INLINE_TYPES.includes?(attachment.mime_type) %>
            <img src="#{url}" alt="#{field_name.camelcase}" loading="lazy">
          <% else %>
            <a href="#{url}"><%= escape_text(attachment.original_filename || "Download") %></a>
          <% end %>
        <% end %>
        VIEW
    end

    private def row_view_source : String
      <<-VIEW
<tr>
  <td><%= @#{variable_name}.id %></td>
#{fields.map { |field_name, type| "  <td>#{field_view(field_name, type)}</td>" }.join("\n")}
  <td>
    <a href="/#{plural_name}/<%= @#{variable_name}.id %>">Show</a>
    <a href="/#{plural_name}/<%= @#{variable_name}.id %>/edit">Edit</a>
  </td>
</tr>
VIEW
    end

    private def details_view_source : String
      <<-VIEW
<dl>
#{fields.map { |field_name, type| "  <dt>#{field_name.camelcase}</dt>\n  <dd>#{field_view(field_name, type)}</dd>" }.join("\n")}
</dl>
VIEW
    end

    private def generate_views
      views_dir = "src/views/#{file_name}"

      template_ext = detect_template_extension

      create_file("#{views_dir}/index.#{template_ext}", index_view_template(template_ext))
      create_file("#{views_dir}/show.#{template_ext}", show_view_template(template_ext))
      create_file("#{views_dir}/new.#{template_ext}", new_view_template(template_ext))
      create_file("#{views_dir}/edit.#{template_ext}", edit_view_template(template_ext))
      create_file("#{views_dir}/_form.#{template_ext}", form_partial_template(template_ext))
    end

    # =========================================================================
    # Migration Generator
    # =========================================================================

    MIGRATIONS_DIRECTORY = "db/migrations"

    # A 14-digit version (`YYYYMMDDHHMMSS`), the second after the latest one in
    # db/migrations when that second is already taken.
    private def next_migration_version : String
      AmberCLI::Generators::ChooseNextMigrationVersion.new(MIGRATIONS_DIRECTORY, Time.utc).perform
    rescue ex : AmberCLI::Generators::ChooseNextMigrationVersion::NoLaterVersionError
      error ex.message.to_s
      exit(1)
    end

    private def generate_migration
      migration_name = name.underscore
      migration_path = "#{MIGRATIONS_DIRECTORY}/#{next_migration_version}_#{migration_name}.sql"

      Dir.mkdir_p(MIGRATIONS_DIRECTORY) unless Dir.exists?(MIGRATIONS_DIRECTORY)

      if fields.empty?
        content = <<-SQL
-- Migration: #{migration_name}
-- Created: #{Time.utc}

-- +micrate Up
-- Add SQL to apply the migration here.

-- +micrate Down
-- Add SQL to roll the migration back here.

SQL
      else
        content = create_table_migration
      end

      create_file(migration_path, content)
      success "Migration created: #{migration_path}"
    end

    private def generate_migration_for_model
      migration_path = "#{MIGRATIONS_DIRECTORY}/#{next_migration_version}_create_#{table_name}.sql"

      Dir.mkdir_p(MIGRATIONS_DIRECTORY) unless Dir.exists?(MIGRATIONS_DIRECTORY)
      create_file(migration_path, create_table_migration)
    end

    # =========================================================================
    # API Generator
    # =========================================================================

    private def generate_api
      info "Generating API: #{class_name}"

      generate_model

      # Generate schema for API validation
      generate_scaffold_schema(["application/json"])

      # API controller (JSON only)
      api_dir = "src/controllers/api"
      Dir.mkdir_p(api_dir) unless Dir.exists?(api_dir)

      api_controller_path = "#{api_dir}/#{file_name}_controller.cr"
      create_file(api_controller_path, api_controller_template)

      spec_path = "spec/controllers/api_#{file_name}_controller_spec.cr"
      create_file(spec_path, api_spec_template)

      add_api_route

      success "API #{class_name} generated successfully!"
      puts ""
      info "Added resources \"/#{plural_name}\", Api::#{controller_name} under /api in config/routes.cr"
      info "Run 'amber database migrate' before calling /api/#{plural_name}."
    end

    private def api_controller_template
      schema_field_assignments = fields.map do |field_name, field_type|
        suffix = field_required?(field_name) ? " || raise(ArgumentError.new(\"#{field_name} is required\"))" : ""
        "      #{variable_name}.#{field_name} = #{assigned_value_source(field_name, field_type, from_form: false)}#{suffix}"
      end.join("\n")

      update_field_assignments = fields.map do |field_name, field_type|
        suffix = field_required?(field_name) ? " || raise(ArgumentError.new(\"#{field_name} is required\"))" : ""
        "        #{variable_name}.#{field_name} = #{assigned_value_source(field_name, field_type, from_form: false)}#{suffix}"
      end.join("\n")

      <<-CONTROLLER
module Api
  class #{controller_name} < ApplicationController
    schema :create, #{class_name}Schema
    schema :update, #{class_name}Schema

    # Answers with every record, newest first.
    def index : String | Int32 | Nil
      #{plural_variable_name} = #{class_name}.order(id: :desc).to_a
      respond_with { json #{plural_variable_name}.to_json }
    end

    # Answers with one record, or 404 when there is none.
    def show : String | Int32 | Nil
      if #{variable_name} = #{class_name}.find(params[:id])
        respond_with { json #{variable_name}.to_json }
      else
        respond_with(404) { json({error: "#{class_name} not found"}.to_json) }
      end
    end

    # Saves the body as a new record: 201 when saved, 422 when it cannot be saved.
    def create : String | Int32 | Nil
      schema = validated_as(#{class_name}Schema)
      #{variable_name} = #{class_name}.new
#{schema_field_assignments}

      if #{variable_name}.save
        respond_with(201) { json #{variable_name}.to_json }
      else
        respond_with(422) { json({error: "Could not create #{class_name}"}.to_json) }
      end
    end

    # Saves the body to one record: 404 when there is none, 422 when it cannot be saved.
    def update : String | Int32 | Nil
      if #{variable_name} = #{class_name}.find(params[:id])
        schema = validated_as(#{class_name}Schema)
#{update_field_assignments}

        if #{variable_name}.save
          respond_with { json #{variable_name}.to_json }
        else
          respond_with(422) { json({error: "Could not update #{class_name}"}.to_json) }
        end
      else
        respond_with(404) { json({error: "#{class_name} not found"}.to_json) }
      end
    end

    # Deletes one record, or answers 404 when there is none.
    def destroy : String | Int32 | Nil
      if #{variable_name} = #{class_name}.find(params[:id])
        #{variable_name}.destroy
        respond_with { json({message: "#{class_name} deleted"}.to_json) }
      else
        respond_with(404) { json({error: "#{class_name} not found"}.to_json) }
      end
    end
#{exact_amount_helpers_source(from_form: false, indent: "    ")}  end
end
CONTROLLER
    end

    # The type a generated API spec parses its response bodies into: the id and,
    # when there is one, the text field the update example changes.
    private def api_record_source(changed_field : Tuple(String, String)?) : String
      changed_field_getter = if changed_field
                               "  getter #{changed_field[0]} : String#{"?" unless field_required?(changed_field[0])}\n"
                             else
                               ""
                             end

      <<-RECORD
# The fields of one #{class_name} in the API's JSON that these specs read.
struct #{class_name}ApiRecord
  include JSON::Serializable

  getter id : Int64
#{changed_field_getter}end

RECORD
    end

    # Returns the updated value for a text-like field in generated specs.
    private def updated_text_value(field_type : String) : String
      field_type == "email" ? "updated@example.com" : "Updated"
    end

    private def api_spec_template
      sample_json = fields.map { |field_name, field_type| json_sample_pairs(field_name, field_type) }.join(", ")
      changed_field = fields.find { |_, type| %w[string text email].includes?(type) }
      updated_value = changed_field ? updated_text_value(changed_field[1]) : nil
      updated_json = fields.map do |field_name, field_type|
        if changed_field && changed_field[0] == field_name && updated_value
          "#{field_name}: #{updated_value.inspect}"
        else
          json_sample_pairs(field_name, field_type)
        end
      end.join(", ")

      post_body = sample_json.empty? ? "{} of String => String" : "{#{sample_json}}"
      put_body = updated_json.empty? ? "{} of String => String" : "{#{updated_json}}"

      update_check = if changed_field && updated_value
                       "      response.json(#{class_name}ApiRecord).#{changed_field[0]}.should eq(#{updated_value.inspect})"
                     else
                       "      response.json(#{class_name}ApiRecord).id.should eq(saved.id)"
                     end

      sample_assignments = fields.empty? ? "" : fields.map { |field_name, field_type| "  saved.#{field_name} = #{sample_expression(field_name, field_type)}" }.join("\n") + "\n"

      <<-SPEC
require "../spec_helper"

#{api_record_source(changed_field)}
#{parent_helpers_source}def create_sample_#{file_name} : #{class_name}
  saved = #{class_name}.new
#{sample_assignments}  saved.save.should be_true
  saved
end

describe Api::#{controller_name} do
  before_each do
    #{class_name}.clear
#{parent_clear_source}  end

  describe "GET /api/#{plural_name}" do
    it "responds with a JSON list, newest first" do
      older = create_sample_#{file_name}
      newer = create_sample_#{file_name}
      response = get("/api/#{plural_name}")
      assert_response_success(response)
      assert_json_content_type(response)
      response.json(Array(#{class_name}ApiRecord)).map(&.id).should eq([newer.id, older.id])
    end
  end

  describe "GET /api/#{plural_name}/:id" do
    it "responds with the record" do
      saved = create_sample_#{file_name}
      response = get("/api/#{plural_name}/\#{saved.id}")
      assert_response_success(response)
      assert_json_content_type(response)
      response.json(#{class_name}ApiRecord).id.should eq(saved.id)
    end

    it "responds with 404 for an unknown id" do
      response = get("/api/#{plural_name}/0")
      assert_response_not_found(response)
      assert_json_content_type(response)
    end
  end

  describe "POST /api/#{plural_name}" do
    it "creates a new #{class_name.underscore}" do
      response = post_json("/api/#{plural_name}", #{post_body})
      assert_response_status(response, 201)
      assert_json_content_type(response)
      response.json(#{class_name}ApiRecord).id.should be > 0
      #{class_name}.all.to_a.size.should eq(1)
    end
  end

  describe "PUT /api/#{plural_name}/:id" do
    it "updates the #{class_name.underscore}" do
      saved = create_sample_#{file_name}
      response = put_json("/api/#{plural_name}/\#{saved.id}", #{put_body})
      assert_response_success(response)
      assert_json_content_type(response)
#{update_check}
    end
  end

  describe "DELETE /api/#{plural_name}/:id" do
    it "deletes the #{class_name.underscore}" do
      saved = create_sample_#{file_name}
      response = delete("/api/#{plural_name}/\#{saved.id}")
      assert_response_success(response)
      #{class_name}.find(saved.id).should be_nil
    end
  end
end
SPEC
    end

    # =========================================================================
    # Auth Generator (V2)
    # =========================================================================

    private def generate_auth
      info "Generating authentication system for #{class_name}"

      template_ext = detect_template_extension

      # The model declares password_digest and email itself; the migration
      # needs them as required columns.
      @fields = [{"email", "string"}, {"password_digest", "string"}]
      @schema_fields = [{"email", "string", true}, {"password_digest", "string", true}]

      create_file("src/models/#{file_name}.cr", auth_model_template)
      generate_migration_for_model
      create_file("spec/models/#{file_name}_spec.cr", auth_model_spec_template)

      create_file("src/controllers/session_controller.cr", session_controller_template(template_ext))
      create_file("src/controllers/registration_controller.cr", registration_controller_template(template_ext))

      create_file("src/views/session/new.#{template_ext}", login_view_template)
      create_file("src/views/registration/new.#{template_ext}", register_view_template)

      create_file("spec/support/csrf_helpers.cr", csrf_helpers_template)
      create_file("spec/controllers/authentication_controller_spec.cr", auth_controller_spec_template)

      add_routes([
        "    get \"/login\", SessionController, :new",
        "    post \"/session\", SessionController, :create",
        "    delete \"/session\", SessionController, :destroy",
        "    get \"/register\", RegistrationController, :new",
        "    post \"/register\", RegistrationController, :create",
      ])

      success "Authentication system generated!"
      puts ""
      info "Added login, logout, and registration routes to config/routes.cr"
      info "Run 'amber database migrate' before opening /register."
    end

    private def auth_model_template
      <<-MODEL
require "crypto/bcrypt/password"

class #{class_name} < Grant::Base
  connection primary
  table #{table_name}

  MINIMUM_PASSWORD_LENGTH = 8

  column id : Int64, primary: true
  column email : String?
  column password_digest : String?

  timestamps

  # The plain-text password is only held in memory. Only its bcrypt digest
  # is stored.
  getter password : String?

  def password=(value : String) : String
    @password = value
    self.password_digest = Crypto::Bcrypt::Password.create(value).to_s
    value
  end

  validate :email, "can't be blank" do |#{variable_name}|
    !#{variable_name}.email.to_s.strip.empty?
  end

  validate :email, "is already taken" do |#{variable_name}|
    email = #{variable_name}.email.to_s
    existing = #{class_name}.find_by(email: email)
    existing.nil? || existing.id == #{variable_name}.id
  end

  validate :password_digest, "can't be blank" do |#{variable_name}|
    !#{variable_name}.password_digest.to_s.empty?
  end

  validate :password, "is too short" do |#{variable_name}|
    plain_text = #{variable_name}.password
    plain_text.nil? || plain_text.size >= MINIMUM_PASSWORD_LENGTH
  end

  # Returns the #{file_name} when the email and password match, otherwise nil.
  def self.authenticate(email : String?, password : String?) : #{class_name}?
    return nil if email.nil? || password.nil?

    #{variable_name} = find_by(email: email)
    return nil if #{variable_name}.nil?

    digest = #{variable_name}.password_digest
    return nil if digest.nil?

    #{variable_name} if Crypto::Bcrypt::Password.new(digest).verify(password)
  rescue Crypto::Bcrypt::Error
    nil
  end
end
MODEL
    end

    private def auth_model_spec_template
      <<-SPEC
require "../spec_helper"

# Saves a #{class_name} with the supplied sign-in credentials.
def create_#{file_name}(email : String = "person@example.com", password : String = "#{SAMPLE_PHRASE}") : #{class_name}
  #{variable_name} = #{class_name}.new
  #{variable_name}.email = email
  #{variable_name}.password = password
  #{variable_name}.save.should be_true
  #{variable_name}
end

describe #{class_name} do
  before_each do
    #{class_name}.clear
  end

  it "uses the #{table_name} table" do
    #{class_name}.table_name.should eq("#{table_name}")
  end

  describe "#password=" do
    it "stores a bcrypt digest and never the plain-text password" do
      #{variable_name} = create_#{file_name}
      #{variable_name}.password_digest.to_s.should_not contain("correct horse")
      #{variable_name}.password_digest.to_s.should start_with("$2")
    end

    context "at the boundary: the shortest password" do
      it "saves the #{file_name}" do
        create_#{file_name}(password: "p" * #{class_name}::MINIMUM_PASSWORD_LENGTH)
        #{class_name}.count.should eq(1)
      end
    end

    context "just past the boundary: one character less" do
      it "does not save the #{file_name}" do
        #{variable_name} = #{class_name}.new
        #{variable_name}.email = "short@example.com"
        #{variable_name}.password = "p" * (#{class_name}::MINIMUM_PASSWORD_LENGTH - 1)
        #{variable_name}.save.should be_false
        #{variable_name}.errors[:password].should eq(["is too short"])
      end
    end
  end

  describe ".authenticate" do
    it "authenticates with the right email and password" do
      created = create_#{file_name}
      found = #{class_name}.authenticate("person@example.com", "correct horse")
      found.should_not be_nil
      found.try(&.id).should eq(created.id)
    end

    context "at the boundary: the shortest password" do
      it "authenticates" do
        shortest_password = "p" * #{class_name}::MINIMUM_PASSWORD_LENGTH
        created = create_#{file_name}(password: shortest_password)
        #{class_name}.authenticate("person@example.com", shortest_password).try(&.id).should eq(created.id)
      end
    end

    context "just past the boundary: an email or password that does not match" do
      it "rejects a wrong password" do
        create_#{file_name}
        #{class_name}.authenticate("person@example.com", "wrong password").should be_nil
      end

      it "rejects an unknown email" do
        #{class_name}.authenticate("nobody@example.com", "correct horse").should be_nil
      end

      it "rejects a missing email or password" do
        #{class_name}.authenticate(nil, "correct horse").should be_nil
        #{class_name}.authenticate("person@example.com", nil).should be_nil
      end
    end
  end

  it "does not save a duplicate email" do
    create_#{file_name}
    duplicate = #{class_name}.new
    duplicate.email = "person@example.com"
    duplicate.password = "another password"
    duplicate.save.should be_false
  end
end
SPEC
    end

    private def session_controller_template(template_ext : String)
      <<-CONTROLLER
class SessionController < ApplicationController
  # Answers with the login form.
  def new : String | Int32 | Nil
    render("new.#{template_ext}")
  end

  # Logs in with the submitted email and password, or shows the form again.
  def create : String | Int32 | Nil
    #{variable_name} = #{class_name}.authenticate(params["email"]?, params["password"]?)

    if #{variable_name}
      context.regenerate_session!
      session[:#{file_name}_id] = #{variable_name}.id.to_s
      flash[:success] = "Welcome back!"
      redirect_to "/"
    else
      response.status_code = 401
      flash[:danger] = "Invalid email or password"
      render("new.#{template_ext}")
    end
  end

  # Logs out and goes to the home page.
  def destroy : String | Int32 | Nil
    session.destroy
    flash[:info] = "You have been logged out"
    redirect_to "/"
  end
end
CONTROLLER
    end

    private def registration_controller_template(template_ext : String)
      <<-CONTROLLER
class RegistrationController < ApplicationController
  # Answers with the form for a new account.
  def new : String | Int32 | Nil
    render("new.#{template_ext}")
  end

  # Saves a new account and logs it in, or shows the form again.
  def create : String | Int32 | Nil
    password = params["password"]?.to_s

    #{variable_name} = #{class_name}.new
    #{variable_name}.email = params["email"]?.to_s
    #{variable_name}.password = password if password == params["password_confirmation"]?.to_s

    if #{variable_name}.save
      context.regenerate_session!
      session[:#{file_name}_id] = #{variable_name}.id.to_s
      flash[:success] = "Welcome! Your account has been created."
      redirect_to "/"
    else
      response.status_code = 422
      flash[:danger] = "Could not create account"
      render("new.#{template_ext}")
    end
  end
end
CONTROLLER
    end

    private def login_view_template
      <<-VIEW
<h1>Login</h1>

<form action="/session" method="POST">
  <%= csrf_tag %>
  <div class="form-group">
    <%= label("email") %>
    <%= email_field("email") %>
  </div>
  <div class="form-group">
    <%= label("password") %>
    <%= password_field("password") %>
  </div>
  <%= submit_button("Login") %>
</form>
VIEW
    end

    private def register_view_template
      <<-VIEW
<h1>Create Account</h1>

<form action="/register" method="POST">
  <%= csrf_tag %>
  <div class="form-group">
    <%= label("email") %>
    <%= email_field("email") %>
  </div>
  <div class="form-group">
    <%= label("password") %>
    <%= password_field("password") %>
  </div>
  <div class="form-group">
    <%= label("password_confirmation", text: "Confirm Password") %>
    <%= password_field("password_confirmation") %>
  </div>
  <%= submit_button("Create Account") %>
</form>
VIEW
    end

    private def auth_controller_spec_template
      <<-SPEC
require "../spec_helper"
require "../support/csrf_helpers"

describe SessionController do
  before_each do
    #{class_name}.clear
  end

  describe "GET /login" do
    it "renders the login form" do
      response = get("/login")
      assert_response_success(response)
      assert_body_contains(response, "Login")
    end
  end

  describe "POST /session" do
    it "logs in with the right password" do
      #{variable_name} = #{class_name}.new
      #{variable_name}.email = "person@example.com"
      #{variable_name}.password = "correct horse"
      #{variable_name}.save.should be_true

      headers = csrf_headers("/login")
      body = HTTP::Params.encode({"email" => "person@example.com", "password" => "correct horse"})
      response = post("/session", body: body, headers: headers)
      assert_redirect_to(response, "/")
    end

    it "rejects a wrong password" do
      headers = csrf_headers("/login")
      body = HTTP::Params.encode({"email" => "person@example.com", "password" => "wrong password"})
      response = post("/session", body: body, headers: headers)
      assert_response_status(response, 401)
    end

    it "rejects a request without a CSRF token" do
      body = HTTP::Params.encode({"email" => "person@example.com", "password" => "correct horse"})
      headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
      response = post("/session", body: body, headers: headers)
      assert_response_status(response, 403)
    end
  end

  describe "DELETE /session" do
    it "logs out" do
      headers = csrf_headers("/login")
      response = delete("/session", headers: headers)
      assert_redirect_to(response, "/")
    end
  end
end

describe RegistrationController do
  before_each do
    #{class_name}.clear
  end

  describe "GET /register" do
    it "renders the registration form" do
      response = get("/register")
      assert_response_success(response)
      assert_body_contains(response, "Create Account")
    end
  end

  describe "POST /register" do
    it "creates an account" do
      headers = csrf_headers("/register")
      body = HTTP::Params.encode({
        "email"                 => "new@example.com",
        "password"              => "correct horse",
        "password_confirmation" => "correct horse",
      })
      response = post("/register", body: body, headers: headers)
      assert_redirect_to(response, "/")
      #{class_name}.all.to_a.size.should eq(1)
    end

    it "does not create an account when the confirmation differs" do
      headers = csrf_headers("/register")
      body = HTTP::Params.encode({
        "email"                 => "new@example.com",
        "password"              => "correct horse",
        "password_confirmation" => "different",
      })
      response = post("/register", body: body, headers: headers)
      assert_response_status(response, 422)
      #{class_name}.all.to_a.size.should eq(0)
    end
  end
end
SPEC
    end

    # =========================================================================
    # SQL Migration Templates
    # =========================================================================

    private def column_type_for(field_type : String) : String
      case field_type
      when "string", "email"         then "VARCHAR(255)"
      when "uuid"                    then database_type == "pg" ? "UUID" : "VARCHAR(36)"
      when "text"                    then "TEXT"
      when "integer", "int", "int32" then "INTEGER"
      when "int64", "reference"      then "BIGINT"
      when "float", "float64"        then "DOUBLE PRECISION"
      when "bool", "boolean"         then "BOOLEAN DEFAULT FALSE"
      when "time", "timestamp"       then "TIMESTAMP"
      else                                "VARCHAR(255)"
      end
    end

    private def create_table_migration
      column_definitions = fields.map do |field_name, field_type|
        next "  #{quoted_identifier("#{field_name}_data")} TEXT" if field_type == "file"
        nullability = field_required?(field_name) ? " NOT NULL" : ""
        if amount_field = exact_amount_fields[field_name]?
          next exact_amount_column_sql(amount_field, nullability)
        end

        "  #{quoted_identifier(field_name)} #{column_type_for(field_type)}#{nullability}"
      end.join(",\n")

      field_sql = column_definitions.empty? ? "" : "#{column_definitions},\n"
      # MySQL 8.4 CREATE INDEX syntax has no IF NOT EXISTS clause; SQLite and PostgreSQL support it.
      create_index_prefix = database_type == "mysql" ? "CREATE INDEX" : "CREATE INDEX IF NOT EXISTS"
      foreign_key_indexes = fields.select { |_, field_type| field_type == "reference" }.join do |field_name, _|
        index_name = "index_#{table_name}_on_#{field_name}"
        "#{create_index_prefix} #{quoted_identifier(index_name)} ON #{quoted_identifier(table_name)} (#{quoted_identifier(field_name)});\n"
      end

      <<-SQL
-- +micrate Up
-- Create #{table_name} table
CREATE TABLE IF NOT EXISTS #{quoted_identifier(table_name)} (
  #{primary_key_sql},
#{field_sql}  #{quoted_identifier("created_at")} TIMESTAMP,
  #{quoted_identifier("updated_at")} TIMESTAMP
);
#{foreign_key_indexes}
-- +micrate Down
DROP TABLE IF EXISTS #{quoted_identifier(table_name)};
SQL
    end

    # =========================================================================
    # View Templates (V2 with form helpers)
    # =========================================================================

    private def index_view_template(ext : String)
      if ext == "slang"
        <<-VIEW
h1 #{plural_class_name}

a href="/#{plural_name}/new" New #{class_name}

table
  thead
    tr
      th ID
#{fields.map { |field_name, _| "      th #{field_name.camelcase}" }.join("\n")}
      th Actions
  tbody
    - @#{plural_variable_name}.each do |#{variable_name}|
      tr
        td = #{variable_name}.id
#{fields.map { |field_name, _| "        td = #{variable_name}.#{field_name}" }.join("\n")}
        td
          a href="/#{plural_name}/\#{#{variable_name}.id}" Show
          a href="/#{plural_name}/\#{#{variable_name}.id}/edit" Edit
VIEW
      else
        <<-VIEW
<h1>#{plural_class_name}</h1>

<a href="/#{plural_name}/new">New #{class_name}</a>

<table>
  <thead>
    <tr>
      <th>ID</th>
#{fields.map { |field_name, _| "      <th>#{field_name.camelcase}</th>" }.join("\n")}
      <th>Actions</th>
    </tr>
  </thead>
  <tbody>
    <% @#{variable_name}_rows.each do |row| %>
      <%= row %>
    <% end %>
  </tbody>
</table>

<nav>
  <% if @page_number > 1 %>
    <a href="/#{plural_name}?page=<%= @page_number - 1 %>">Newer</a>
  <% end %>
  <% if @has_next_page %>
    <a href="/#{plural_name}?page=<%= @page_number + 1 %>">Older</a>
  <% end %>
</nav>
VIEW
      end
    end

    private def show_view_template(ext : String)
      if ext == "slang"
        <<-VIEW
h1 #{class_name}

dl
#{fields.map { |field_name, _| "  dt #{field_name.camelcase}\n  dd = @#{variable_name}.#{field_name}" }.join("\n")}

a href="/#{plural_name}" Back
a href="/#{plural_name}/\#{@#{variable_name}.id}/edit" Edit
VIEW
      else
        <<-VIEW
<h1>#{class_name}</h1>

<%= @#{variable_name}_details %>

<a href="/#{plural_name}">Back</a>
<a href="/#{plural_name}/<%= @#{variable_name}.id %>/edit">Edit</a>
VIEW
      end
    end

    private def new_view_template(ext : String)
      if ext == "slang"
        <<-VIEW
h1 New #{class_name}

== render(partial: "_form.slang")

a href="/#{plural_name}" Back
VIEW
      else
        <<-VIEW
<h1>New #{class_name}</h1>

<%= render(partial: "_form.ecr") %>

<a href="/#{plural_name}">Back</a>
VIEW
      end
    end

    private def edit_view_template(ext : String)
      if ext == "slang"
        <<-VIEW
h1 Edit #{class_name}

== render(partial: "_form.slang")

a href="/#{plural_name}" Back
VIEW
      else
        <<-VIEW
<h1>Edit #{class_name}</h1>

<%= render(partial: "_form.ecr") %>

<a href="/#{plural_name}">Back</a>
VIEW
      end
    end

    private def legacy_form_partial : String
      form_fields = fields.map do |field_name, field_type|
        input_type = case field_type
                     when "text"                                                              then "textarea"
                     when "bool", "boolean"                                                   then "checkbox"
                     when "integer", "int", "int32", "int64", "reference", "float", "decimal" then "number"
                     else                                                                          "text"
                     end

        if input_type == "textarea"
          <<-FIELD
  .form-group
    label #{field_name.camelcase}
    textarea name="#{field_name}" = @#{variable_name}.try(&.#{field_name})
FIELD
        elsif input_type == "checkbox"
          <<-FIELD
  .form-group
    label
      input type="checkbox" name="#{field_name}" checked=@#{variable_name}.try(&.#{field_name})
      | #{field_name.camelcase}
FIELD
        else
          <<-FIELD
  .form-group
    label #{field_name.camelcase}
    input type="#{input_type}" name="#{field_name}" value=@#{variable_name}.try(&.#{field_name})
FIELD
        end
      end.join("\n")

      <<-VIEW
- form_action = @#{variable_name}.persisted? ? "/#{plural_name}/\#{@#{variable_name}.id}" : "/#{plural_name}"
== form(action: form_action, method: "post") do
  - if @#{variable_name}.persisted?
    input type="hidden" name="_method" value="PATCH"
#{form_fields}
  button type="submit" Save
VIEW
    end

    private def file_input(field_name : String) : String
      # The typed column still holds the saved file when a replacement fails validation.
      <<-FIELD
                <div class="form-group">
                  <%= label("#{field_name}") %>
                  <input id="#{field_name}" type="file" name="#{field_name}" accept="<%= FormUploads::ACCEPTED_TYPES.join(",") %>"#{field_required?(field_name) ? %( <%= "required" unless @#{variable_name}.persisted? %>) : ""}>
                  <% if @#{variable_name}.persisted? && (attachment = @#{variable_name}.#{field_name}_data) %>
                    <span><%= HTML.escape(attachment.original_filename || "Download") %></span>
                    <label><input type="checkbox" name="remove_#{field_name}" value="1"> Remove #{field_name}</label>
                  <% end %>
                  <% @#{variable_name}.errors[:#{field_name}].each do |message| %>
                    <span role="alert"><%= HTML.escape(message) %></span>
                  <% end %>
                </div>
              FIELD
    end

    private def form_partial_template(ext : String)
      return legacy_form_partial if ext == "slang"
      form_fields = fields.map do |field_name, field_type|
        case field_type
        when "file"
          file_input(field_name)
        when "text"
          <<-FIELD
  <div class="form-group">
    <%= label("#{field_name}") %>
    <%= text_area("#{field_name}", value: @#{variable_name}.#{field_name}?) %>
  </div>
FIELD
        when "bool", "boolean"
          <<-FIELD
  <div class="form-group">
    <%= checkbox("#{field_name}", checked: @#{variable_name}.#{field_name}? || false, value: "true") %>
    <%= label("#{field_name}") %>
  </div>
FIELD
        when "email"
          <<-FIELD
  <div class="form-group">
    <%= label("#{field_name}") %>
    <%= email_field("#{field_name}", value: @#{variable_name}.#{field_name}?) %>
  </div>
FIELD
        when "time", "timestamp"
          <<-FIELD
  <div class="form-group">
    <%= label("#{field_name}") %>
    <%= text_field("#{field_name}", value: @#{variable_name}.#{field_name}?.try(&.to_rfc3339)) %>
  </div>
FIELD
        when "reference"
          <<-FIELD
  <div class="form-group">
    <%= label("#{field_name}") %>
    <%= number_field("#{field_name}", value: @#{variable_name}.#{field_name}?, required: true, min: 1) %>
  </div>
FIELD
        when "decimal", "money"
          exact_amount_form_field(exact_amount_field_of(field_name, field_type))
        when "integer", "int", "int32", "int64", "float", "float64"
          <<-FIELD
  <div class="form-group">
    <%= label("#{field_name}") %>
    <%= number_field("#{field_name}", value: @#{variable_name}.#{field_name}?) %>
  </div>
FIELD
        else
          <<-FIELD
  <div class="form-group">
    <%= label("#{field_name}") %>
    <%= text_field("#{field_name}", value: @#{variable_name}.#{field_name}?) %>
  </div>
FIELD
        end
      end.join("\n")

      <<-VIEW
<% unless @errors.empty? && @list_of_save_error_messages.empty? %>
  <div class="form-errors" role="alert">
    <p>Please correct the following:</p>
    <ul>
      <% @errors.each do |error| %>
        <li><%= HTML.escape(error.field) %>: <%= HTML.escape(error.message || "is invalid") %></li>
      <% end %>
      <% @list_of_save_error_messages.each do |message| %>
        <li><%= HTML.escape(message) %></li>
      <% end %>
    </ul>
  </div>
<% end %>

<form action="<%= @#{variable_name}.persisted? ? "/#{plural_name}/\#{@#{variable_name}.id}#{list_of_file_fields.empty? ? "" : "?_method=PATCH"}" : "/#{plural_name}" %>" method="POST"#{list_of_file_fields.empty? ? "" : %( enctype="multipart/form-data")}>
  <%= csrf_tag %>
  <% if @#{variable_name}.persisted? %>
    <%= hidden_field("_method", "PATCH") %>
  <% end %>
#{form_fields}
  <%= submit_button("Save") %>
</form>
VIEW
    end

    # =========================================================================
    # Helper Methods
    # =========================================================================

    private def class_name
      name.camelcase
    end

    private def plural_class_name
      pluralize(class_name)
    end

    private def controller_name
      "#{class_name}Controller"
    end

    private def file_name
      name.underscore
    end

    private def table_name
      pluralize(name.underscore)
    end

    # The local variable that holds one record: `pet` for a `Pet`. A model such
    # as `Item` or `Case` holds it in `item_record` or `case_record`.
    private def variable_name : String
      [file_name, plural_name].any? { |local_name| needs_record_suffix?(local_name) } ? "#{file_name}_record" : file_name
    end

    # Returns whether *local_name* is a Crystal keyword, most of which the
    # compiler refuses as a variable, or a name `amber-lsp check` reports as vague.
    private def needs_record_suffix?(local_name : String) : Bool
      Crystal::Keyword.values.any? { |keyword| keyword.to_s == local_name } ||
        AmberLSP::Rules::Library::Support::VagueName.vague?(local_name)
    end

    private def plural_variable_name : String
      pluralize(variable_name)
    end

    private def plural_name
      pluralize(name.underscore)
    end

    # Controller names are conventionally plural (for example `Posts`). Avoid
    # turning an already-plural resource into `postses` in route guidance.
    private def controller_resource_name
      file_name.ends_with?("s") ? file_name : plural_name
    end

    private def default_actions
      %w[index show new create edit update destroy]
    end

    private def field_required?(field_name : String) : Bool
      schema_fields.find { |field| field[0] == field_name }.try(&.[2]) || false
    end

    private def database_type : String
      Amber::CLI.config.database
    end

    # *identifier* (a table, column or index name) quoted for the application's
    # database, so an SQL keyword such as `order` works as a name: backticks on
    # MySQL, double quotes on PostgreSQL and SQLite. A quote character inside
    # the name is doubled.
    private def quoted_identifier(identifier : String) : String
      quote = database_type == "mysql" ? "`" : "\""
      "#{quote}#{identifier.gsub(quote, quote * 2)}#{quote}"
    end

    private def primary_key_sql : String
      column_type = case database_type
                    when "pg"    then "BIGSERIAL PRIMARY KEY"
                    when "mysql" then "BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY"
                    else              "INTEGER PRIMARY KEY AUTOINCREMENT"
                    end
      "#{quoted_identifier("id")} #{column_type}"
    end

    private def csrf_helpers_template
      <<-'SUPPORT'
require "../spec_helper"

class CsrfTokenNotFound < Exception
end

# Amber's CSRF pipe rejects POST, PUT, PATCH, and DELETE requests unless they
# carry the token stored in the session. These helpers work the way a browser
# does: request a page that renders a form, then send the session cookie and
# the token from that page with the next request.
module CsrfSpecHelpers
  # Headers that make a write request pass the CSRF pipe. `form_path` must be
  # a page that renders `csrf_tag`, such as a new or edit form.
  def csrf_headers(form_path : String, content_type : String = "application/x-www-form-urlencoded") : HTTP::Headers
    page = get(form_path)
    token_match = page.body.match(/name="_csrf" value="([^"]+)"/)
    raise CsrfTokenNotFound.new("No CSRF token found in GET #{form_path}; render csrf_tag in that page") if token_match.nil?

    headers = HTTP::Headers{"X-CSRF-TOKEN" => token_match[1], "Content-Type" => content_type}
    set_cookies = page.headers.get?("Set-Cookie")
    unless set_cookies.nil?
      headers["Cookie"] = set_cookies.map { |cookie| cookie.split(';').first }.join("; ")
    end
    headers
  end
end

include CsrfSpecHelpers
SUPPORT
    end

    # Both encodings must save the same typed values. Reuse each submitted
    # parent ID because evaluating its sample expression creates a new parent.
    private def saved_form_checks : String
      checks = ["      list_of_records = #{class_name}.all.to_a", "      list_of_records.size.should eq(1)"]
      unless list_of_scalar_fields.empty?
        checks << "      created = list_of_records.first"
        list_of_scalar_fields.each do |field_name, field_type|
          expected = field_type == "reference" ? %(form_values[#{field_name.inspect}].to_i64) : sample_expression(field_name, field_type)
          checks << "      created.#{field_name}.should eq(#{expected})"
        end
      end
      checks.join("\n")
    end

    # A Crystal Hash(String, String) literal of sample form values, used to
    # build request bodies in generated specs.
    private def form_hash_literal(override_field : String? = nil, override_value : String? = nil) : String
      pairs = list_of_scalar_fields.map do |field_name, field_type|
        value = if field_name == override_field
                  override_value.to_s.inspect
                elsif field_type == "reference"
                  "create_parent_#{field_name.chomp("_id")}.id.to_s"
                elsif amount_field = exact_amount_fields[field_name]?
                  amount_field.sample_amount.inspect
                else
                  sample_form_value(field_type).inspect
                end
        pair = "#{field_name.inspect} => #{value}"
        if (amount_field = exact_amount_fields[field_name]?) && amount_field.has_a_currency_column?
          pair += ", #{amount_field.currency_column_name.inspect} => #{amount_field.sample_currency_code.inspect}"
        end
        pair
      end
      "{#{pairs.join(", ")}} of String => String"
    end

    # Crystal source for a typed sample value of one field.
    private def sample_expression(field_name : String, field_type : String) : String
      if field_type == "reference"
        "create_parent_#{field_name.chomp("_id")}.id"
      elsif AmberCLI::Generators::ExactAmountField.kind?(field_type)
        exact_amount_field_of(field_name, field_type).sample_literal
      else
        sample_literal(field_type)
      end
    end

    # Spec helpers that create the parent record of each `belongs_to`.
    # Grant validates that the parent exists, so a child cannot be saved
    # without one. Required (non-nilable) columns of an existing parent model
    # are filled in from its source file.
    private def parent_helpers_source : String
      references.map do |association_name|
        parent_class = association_name.camelcase
        assignments = required_column_assignments(association_name).map { |line| "  #{line}\n" }.join
        "def create_parent_#{association_name} : #{parent_class}\n" \
        "  parent = #{parent_class}.new\n" \
        "#{assignments}" \
        "  parent.save(validate: false).should be_true\n" \
        "  parent\n" \
        "end\n\n"
      end.join
    end

    # Generated specs showing that a create naming a parent that does not exist
    # answers 422 with the reason on the form, instead of saving or redirecting.
    private def missing_parent_specs : String
      references.join do |association_name|
        body = form_hash_literal("#{association_name}_id", "0")
        <<-SPEC

    it "refuses a #{association_name.underscore.gsub("_", " ")} that does not exist" do
      headers = csrf_headers("/#{plural_name}/new")
      response = post("/#{plural_name}", body: HTTP::Params.encode(#{body}), headers: headers)
      assert_response_status(response, 422)
      response.body.should contain("must exist")
      #{class_name}.all.to_a.size.should eq(0)
    end

SPEC
      end
    end

    private def parent_clear_source : String
      references.map { |association_name| "    #{association_name.camelcase}.clear\n" }.join
    end

    private def required_column_assignments(association_name : String) : Array(String)
      model_path = "src/models/#{association_name.underscore}.cr"
      return [] of String unless File.exists?(model_path)

      File.read_lines(model_path).compact_map do |line|
        if amount_match = line.match(/^\s*column (\w+) : Grant::(Decimal128|Money)(?:,(.*))?$/)
          next exact_amount_parent_assignment(amount_match[1], amount_match[2], amount_match[3]?)
        end

        match = line.match(/^\s*column (\w+) : (String|Int32|Int64|Float64|Bool|Time)\s*$/)
        next if match.nil?

        literal = case match[2]
                  when "String"  then "\"Sample\""
                  when "Int32"   then "1"
                  when "Int64"   then "1_i64"
                  when "Float64" then "1.5"
                  when "Bool"    then "true"
                  else                "Time.utc(2026, 1, 1)"
                  end
        "parent.#{match[1]} = #{literal}"
      end
    end

    private def sample_form_value(field_type : String) : String
      case field_type
      when "text"                                          then "Sample text"
      when "email"                                         then "sample@example.com"
      when "integer", "int", "int32", "int64", "reference" then "1"
      when "float", "float64"                              then "1.5"
      when "decimal", "money"                              then "19.99"
      when "bool", "boolean"                               then "true"
      when "time", "timestamp"                             then "2026-01-01T00:00:00Z"
      when "uuid"                                          then "3f2b8c1e-5d4a-4e6f-9b7a-1c2d3e4f5a6b"
      else                                                      "Sample"
      end
    end

    # Crystal source for a typed sample value, used to build records in specs.
    private def sample_literal(field_type : String) : String
      case field_type
      when "integer", "int", "int32" then "1"
      when "int64", "reference"      then "1_i64"
      when "float", "float64"        then "1.5"
      when "bool", "boolean"         then "true"
      when "time", "timestamp"       then "Time.utc(2026, 1, 1)"
      else                                sample_form_value(field_type).inspect
      end
    end

    # =========================================================================
    # Exact amounts (decimal and money fields)
    # =========================================================================

    # The options `read_field_type` recorded for a `decimal` or `money` field,
    # or the defaults when the field was added without them.
    private def exact_amount_field_of(field_name : String, field_type : String) : AmberCLI::Generators::ExactAmountField
      exact_amount_fields[field_name]? || AmberCLI::Generators::ExactAmountField.parse(field_name, field_type)
    end

    # The schema field for a money field's currency code, which is required when the amount is.
    private def currency_schema_field(field_name : String, is_required : Bool) : String
      amount_field = exact_amount_fields[field_name]?
      return "" unless amount_field && amount_field.has_a_currency_column?

      required_option = is_required ? ", required: true" : ""
      "\n  field :#{amount_field.currency_column_name}, String#{required_option}"
    end

    # A schema check that each amount is an exact decimal and each currency an
    # ISO 4217 code, so bad input answers 422 before the action runs.
    private def exact_amount_validations_source : String
      return "" if exact_amount_fields.empty?

      amount_names = exact_amount_fields.keys.join(" ")
      currency_names = exact_amount_fields.values.select(&.has_a_currency_column?).map(&.currency_column_name).join(" ")
      currency_check = if currency_names.empty?
                         ""
                       else
                         <<-CHECK


    %w[#{currency_names}].each do |field_name|
      currency_code = amount_field_text(field_name).upcase
      next if currency_code.empty? || Grant::Currency.find?(currency_code)

      @errors << Amber::Schema::CustomValidationError.new(field_name, "is not an ISO 4217 currency code", "invalid_currency")
    end
CHECK
                       end

      <<-SOURCE

  validate :check_exact_amounts

  # Amounts arrive as text so that every digit is kept.
  def check_exact_amounts : Nil
    %w[#{amount_names}].each do |field_name|
      amount_text = amount_field_text(field_name)
      next if amount_text.empty? || Grant::Decimal128.parse?(amount_text)

      @errors << Amber::Schema::CustomValidationError.new(field_name, "is not an exact decimal number", "invalid_decimal")
    end#{currency_check}
  end

  # Amber checks for missing keys. A browser sends a present but empty value.
  private def amount_field_text(field_name : String) : String
    text = @raw_data[field_name]?.to_s.strip
    if text.empty? && @raw_data.has_key?(field_name) && self.class.required_fields.includes?(field_name)
      @errors << Amber::Schema::RequiredFieldError.new(field_name)
    end
    text
  end

SOURCE
    end

    # Crystal source for the value a controller assigns to one model field.
    # A form posts every value as text, and Amber's form parser reads a number
    # as Float64, which keeps only about 15 digits, so a scaffold reads an
    # amount from the posted text itself. A JSON API reads it from the schema,
    # where a JSON string keeps every digit.
    private def assigned_value_source(field_name : String, field_type : String, from_form : Bool) : String
      amount_field = exact_amount_fields[field_name]?
      return "schema.#{field_name}" unless amount_field

      amount_text = from_form ? %(submitted_text("#{field_name}")) : "schema.#{field_name}"
      return "exact_decimal(#{amount_text})" unless amount_field.money?

      currency_code = if fixed_currency_code = amount_field.fixed_currency_code
                        fixed_currency_code.inspect
                      elsif from_form
                        %(submitted_text("#{amount_field.currency_column_name}"))
                      else
                        "schema.#{amount_field.currency_column_name}"
                      end
      "exact_money(#{amount_text}, #{currency_code})"
    end

    # Private controller methods that turn submitted text into exact amounts.
    private def exact_amount_helpers_source(from_form : Bool, indent : String) : String
      return "" if exact_amount_fields.empty?

      list_of_methods = [] of String
      if from_form
        list_of_methods << <<-METHOD
# The text the form posted for one field, before any number parsing.
private def submitted_text(field_name : String) : String?
  form = request.params.url_encoded_form? ? request.params.form_params : request.params.multipart_form_params
  form[field_name]?
end
METHOD
      end

      list_of_methods << <<-METHOD
# Blank text means no amount. The schema has already checked that the text is an exact decimal.
private def exact_decimal(amount_text : String?) : Grant::Decimal128?
  return nil if amount_text.nil?

  trimmed_text = amount_text.strip
  return nil if trimmed_text.empty?

  Grant::Decimal128.parse(trimmed_text)
end
METHOD

      if exact_amount_fields.values.any?(&.money?)
        list_of_methods << <<-METHOD
private def exact_money(amount_text : String?, currency_code : String?) : Grant::Money?
  amount = exact_decimal(amount_text)
  return nil if amount.nil? || currency_code.nil? || currency_code.blank?

  Grant::Money.new(amount, currency_code.strip.upcase)
end
METHOD
      end

      indented_methods = list_of_methods.map do |method_source|
        method_source.lines.map { |line| line.empty? ? "" : "#{indent}#{line}" }.join("\n")
      end
      "\n#{indented_methods.join("\n\n")}\n"
    end

    # `name: value` pairs for a generated JSON request body. Amounts are JSON
    # strings so that every digit survives.
    private def json_sample_pairs(field_name : String, field_type : String) : String
      amount_field = exact_amount_fields[field_name]?
      return "#{field_name}: #{sample_expression(field_name, field_type)}" unless amount_field

      pairs = "#{field_name}: #{amount_field.sample_amount.inspect}"
      if amount_field.has_a_currency_column?
        pairs += ", #{amount_field.currency_column_name}: #{amount_field.sample_currency_code.inspect}"
      end
      pairs
    end

    # Crystal source for a sample `JSON::Any` value in a generated schema spec.
    private def schema_sample_value(field_name : String, field_type : String) : String
      case field_type
      when "string", "text"          then "\"test_value\""
      when "uuid"                    then sample_form_value(field_type).inspect
      when "email"                   then "\"test@example.com\""
      when "integer", "int", "int32" then "1"
      when "int64", "reference"      then "1_i64"
      when "float", "float64"        then "1.0"
      when "decimal", "money"        then exact_amount_field_of(field_name, field_type).sample_amount.inspect
      when "bool", "boolean"         then "false"
      when "time", "timestamp"       then "\"2024-01-01T00:00:00Z\""
      else                                "\"test_value\""
      end
    end

    # The migration lines for an amount column and, for money without a fixed
    # currency, its companion currency column.
    private def exact_amount_column_sql(amount_field : AmberCLI::Generators::ExactAmountField, nullability : String) : String
      if note = amount_field.comparison_note(database_type)
        warning note
      end

      column_sql = "  #{quoted_identifier(amount_field.field_name)} #{amount_field.sql_type(database_type)}#{nullability}"
      if amount_field.has_a_currency_column?
        column_sql += ",\n  #{quoted_identifier(amount_field.currency_column_name)} #{amount_field.currency_sql_type(database_type)}#{nullability}"
      end
      column_sql
    end

    # A number input whose step is one unit of the column's last decimal place,
    # plus a currency input for money without a fixed currency.
    private def exact_amount_form_field(amount_field : AmberCLI::Generators::ExactAmountField) : String
      field_name = amount_field.field_name
      required_attribute = field_required?(field_name) ? " required" : ""
      amount_value = amount_field.money? ? "@#{variable_name}.#{field_name}?.try(&.amount)" : "@#{variable_name}.#{field_name}?"

      form_field = <<-FIELD
  <div class="form-group">
    <%= label("#{field_name}") %>
    <input type="number" name="#{field_name}" id="#{field_name}" step="#{amount_field.input_step}" value="<%= HTML.escape(#{amount_value}.to_s) %>"#{required_attribute} />
  </div>
FIELD
      return form_field unless amount_field.has_a_currency_column?

      currency_name = amount_field.currency_column_name
      form_field + "\n" + <<-FIELD
  <div class="form-group">
    <%= label("#{currency_name}") %>
    <%= text_field("#{currency_name}", value: @#{variable_name}.#{field_name}?.try(&.currency.code) || "#{amount_field.sample_currency_code}", maxlength: 3, required: #{field_required?(field_name)}) %>
  </div>
FIELD
    end

    # A generated spec that posts the sample form and reads the amounts back,
    # equal by value at the column's scale.
    private def exact_amount_round_trip_spec(sample_hash : String) : String
      return "" if exact_amount_fields.empty?

      checks = exact_amount_fields.values.map do |amount_field|
        "        created.#{amount_field.field_name}.should eq(#{amount_field.sample_literal})"
      end

      <<-SPEC

    it "keeps every digit of the submitted amounts" do
      headers = csrf_headers("/#{plural_name}/new")
      post("/#{plural_name}", body: HTTP::Params.encode(#{sample_hash}), headers: headers)
      if created = #{class_name}.all.to_a.first?
#{checks.join("\n")}
      else
        fail "#{class_name} was not created"
      end
    end

SPEC
    end

    # A sample for a required amount column of a parent model, read from its
    # `column` line, such as `column total : Grant::Money, currency: "EUR"`.
    private def exact_amount_parent_assignment(column_name : String, type_name : String, options_text : String?) : String
      if type_name == "Money"
        currency_match = options_text.try(&.match(/currency:\s*"([A-Za-z]{3})"/))
        currency_code = currency_match ? currency_match[1] : "USD"
        %(parent.#{column_name} = Grant::Money.new(Grant::Decimal128.parse("1"), "#{currency_code}"))
      else
        %(parent.#{column_name} = Grant::Decimal128.parse("1"))
      end
    end

    # Public reads go on the lean pipeline; everything else keeps the session pipes.
    private def add_resource_route
      attachment_routes = list_of_file_fields.map do |field_name, _|
        %(    get "/#{plural_name}/:id/#{field_name}", #{controller_name}, :serve_#{field_name}, constraints: {"id" => :numeric})
      end
      routes_path = "config/routes.cr"
      if !attachment_routes.empty?
        routes = File.read(routes_path)
        newline = routes.includes?("\r\n") ? "\r\n" : "\n"
        lines = [%(    resources "/#{plural_name}", #{controller_name})] + attachment_routes
        updated = routes.lines(chomp: false).map do |line|
          plain_web_group?(line) ? line.chomp + newline + lines.join(newline) + newline : line
        end
        File.write(routes_path, updated.join)
      elsif File.exists?(routes_path) && File.read(routes_path).includes?(LEAN_READ_ROUTES_ANCHOR)
        add_routes([
          "    get \"/#{plural_name}\", #{controller_name}, :index",
          "    get \"/#{plural_name}/:id\", #{controller_name}, :show, constraints: {\"id\" => :numeric}",
        ], LEAN_READ_ROUTES_ANCHOR)
        add_routes(["    resources \"/#{plural_name}\", #{controller_name}, except: [:index, :show]"])
      else
        add_routes(["    resources \"/#{plural_name}\", #{controller_name}"])
      end
    end

    private def add_api_route
      routes_path = "config/routes.cr"
      unless File.exists?(routes_path)
        warning "Could not add the API route because #{routes_path} does not exist."
        return
      end

      content = File.read(routes_path)
      route = "    resources \"/#{plural_name}\", Api::#{controller_name}, except: [:new, :edit]"
      return if content.includes?(route)

      newline = content.includes?("\r\n") ? "\r\n" : "\n"
      active_anchor = "  routes :api, \"/api\" do"
      commented_block = /(?:^  # API routes must stay[^\n]*\n  # would otherwise[^\n]*\n)?^  # routes :api do\r?\n  # end\r?\n(?:\r?\n)?/m
      static_anchor = "  routes :static do"
      api_block = "#{active_anchor}#{newline}#{route}#{newline}  end#{newline}#{newline}"

      if content.includes?(active_anchor)
        File.write(routes_path, content.sub(active_anchor, "#{active_anchor}#{newline}#{route}"))
      elsif content.includes?(static_anchor)
        # The static block ends in a wildcard GET route, so the API routes
        # must be declared before it or GET /api/... falls through to it.
        File.write(routes_path, content.sub(commented_block, "").sub(static_anchor, "#{api_block}#{static_anchor}"))
      else
        warning "Could not find a place for the API routes block in #{routes_path}."
        info "Add this before the static routes in config/routes.cr:"
        info "  routes :api, \"/api\" do"
        info route
        info "  end"
      end
    end

    private def add_routes(route_lines : Array(String), anchor : String = WEB_ROUTES_ANCHOR)
      routes_path = "config/routes.cr"
      unless File.exists?(routes_path)
        warning "Could not add routes because #{routes_path} does not exist."
        return
      end

      content = File.read(routes_path)
      unless content.includes?(anchor)
        warning "Could not find the web routes block in #{routes_path}."
        return
      end

      newline = content.includes?("\r\n") ? "\r\n" : "\n"
      missing = route_lines.reject { |line| content.includes?(line) }
      return if missing.empty?

      File.write(routes_path, content.sub(anchor, "#{anchor}#{newline}#{missing.join(newline)}"))
    end

    private def field_assignments
      fields.map do |field_name, _|
        "    #{variable_name}.#{field_name} = params[:#{field_name}]"
      end.join("\n")
    end

    private def field_assignments_with_prefix
      fields.map do |field_name, _|
        "      #{variable_name}.#{field_name} = params[:#{field_name}]"
      end.join("\n")
    end

    # The plural of *word* by its last letters. A `y` after a consonant becomes
    # `ies` (`city`, `cities`); after a vowel, or as the whole word, it takes an
    # `s` (`day`, `days`; `Ay`, `Ays`; `y`, `ys`).
    private def pluralize(word : String) : String
      return word if word.empty?

      if word.matches?(/[^aeiouAEIOU]y\z/)
        word[0..-2] + "ies"
      elsif word.ends_with?("s") || word.ends_with?("x") || word.ends_with?("z") ||
            word.ends_with?("ch") || word.ends_with?("sh")
        word + "es"
      elsif word.ends_with?("f")
        word[0..-2] + "ves"
      elsif word.ends_with?("fe")
        word[0..-3] + "ves"
      else
        word + "s"
      end
    end

    # Apps made by Amber CLI 2.0.16 and earlier require their controllers by glob
    # alone. A glob loads files in name order, so a controller named Account or
    # Address loads before ApplicationController and the build stops on an
    # undefined constant. This adds the explicit require ahead of each such glob
    # in the app main file, spec/spec_helper.cr and db/seeds.cr.
    private def load_application_controller_first : Nil
      return unless File.exists?("src/controllers/application_controller.cr")

      list_of_entry_files = Dir.glob("src/*.cr") + ["spec/spec_helper.cr", "db/seeds.cr"]
      list_of_entry_files.each do |entry_file|
        next unless File.exists?(entry_file)

        source = File.read(entry_file)
        updated_source = String.build do |io|
          source.each_line(chomp: false) do |line|
            glob_require = line.rstrip
            if glob_require.starts_with?(%(require ")) && glob_require.ends_with?(%(controllers/**"))
              path_prefix = glob_require.lchop(%(require ")).rchop(%(controllers/**"))
              explicit_require = %(require "#{path_prefix}controllers/application_controller")
              io << explicit_require << '\n' unless source.includes?(explicit_require)
            end
            io << line
          end
        end
        next if updated_source == source

        File.write(entry_file, updated_source)
        info "Updated: #{entry_file} (ApplicationController now loads before the other controllers)"
      end
    end

    private def detect_template_extension
      "ecr"
    end

    private def create_file(path : String, content : String)
      dir = File.dirname(path)
      Dir.mkdir_p(dir) unless Dir.exists?(dir)

      if File.exists?(path)
        warning "Skipped (exists): #{path}"
      else
        File.write(path, content.ends_with?("\n") ? content : "#{content}\n")
        info "Created: #{path}"
      end
    end
  end
end

# Register the command
AmberCLI::Core::CommandRegistry.register("generate", ["g"], AmberCLI::Commands::GenerateCommand)
