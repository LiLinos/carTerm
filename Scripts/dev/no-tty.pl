#!/usr/bin/perl
# Runs a command without the terminal window it was started from: no-tty.pl <command> [args…]
# Some tests start interactive shells; as background jobs of a terminal, job control stops
# those for good and the test run never ends. Ctrl-C is passed on.
use strict; use warnings; use POSIX ();
my $c = fork // die "fork: $!";
if (!$c) { POSIX::setsid(); exec { $ARGV[0] } @ARGV or die "$ARGV[0]: $!\n"; }
$SIG{INT} = $SIG{TERM} = $SIG{HUP} = sub { kill 'INT', -$c };
1 while waitpid($c, 0) == -1 && $!{EINTR};
exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
