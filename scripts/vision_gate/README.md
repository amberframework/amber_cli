# Reading a Vision run

Open the job summary for each target. Check the recorded compiler and build flags,
then read the SQLite, PostgreSQL and MySQL rows with and without TLS. Each row
reports its linked libraries, symbol counts, warning count and round-trip result.
The tool table covers the CLI, language server, Minecart and compiler. In the
controls section, an expected rejection proves that the checker detects the fault.

For timing, compare the duration of each job with the duration of the entire
workflow. The latter includes waiting for hosted runners. The app check is only
one step of each job. Include installation and the CLI build in the job total.
