# Answers what stands under *folder_path*: each path below it, with the bytes and
# mode of a file, the target of a link, and `nil` bytes for a folder.
def remember_every_file(folder_path : String) : Hash(String, {String, Bytes?})
  Dir.glob(File.join(folder_path, "**", "*"), match: :all, follow_symlinks: false).sort!.to_h do |path|
    info = File.info(path, follow_symlinks: false)
    kept = if info.symlink?
             {"link to #{File.readlink(path)}", nil}
           elsif info.directory?
             {"folder #{info.permissions.value}", nil}
           else
             {"file #{info.permissions.value} #{info.modification_time}", File.open(path, &.getb_to_end)}
           end
    {path, kept}
  end
end
