{ Out of memory as an exception that can be caught, for libpja and the
  zpaq-std plugin on Unix. On Windows pjaheap does the same job.

  When FreePascal's heap cannot grow it raises EOutOfMemory, and recording
  an exception takes a little heap itself: with none left the runtime ends
  the process (Halt(217)), the host with it. Here a small block the system
  has no memory for comes from slots that exist from the start, so an
  exception can always be recorded, and only a larger one raises. (The PZA
  project found the problem; its pzareserve.pas gives address space back
  before each exception. With several threads failing at once, others take
  what is given back.)

  Threads end the process in two more ways: FreePascal does not look at
  whether the system had memory for a thread's threadvars, and glibc aborts
  when it cannot load libgcc_s, which it does when the process's first
  thread ends. So RoomForThread and RoomForCall look for the room first.
  Another thread may still take it in between: that gap is small, and it
  cannot be closed from here.

  Nothing here acts until InstallReserve (the pja command never calls it). }
unit pjareserve;

{$mode objfpc}{$H+}

interface

{ the slots in place, from now on; more calls change nothing. A program
  with a memory manager of its own keeps it, without this }
procedure InstallReserve;
{ at the start of a call from the host, before its exceptions and
  threadvars (so not in a function with strings or arrays among its
  variables: those use them before its first line): False when there is no
  memory even for them, and the call has to end with its error for that }
function RoomForCall: Boolean;
{ before creating a thread: False when there is no room for one, and none
  has to be created }
function RoomForThread: Boolean;
{ after creating it (suspended): waits until it has its threadvars, so that
  what its creator does next, the next thread first, does not take their
  memory }
procedure ThreadBegun;

{ FreeMem for a block given to the host, which may give it back on a thread
  that has no threadvars yet: with no memory for them it waits for the next
  call of these two }
procedure FreeOrLater(p: Pointer);

implementation

{$ifdef unix}
uses SysUtils, BaseUnix;

const
  SLOT_COUNT = 2048;
  SLOT_BYTES = 256;
  { who may take slots: any small block the first half; blocks of an
    exception record's sizes a quarter more; a raise from here them all.
    So a file with thousands of small parts does not leave a raise without }
  FOR_ALL = SLOT_COUNT div 2;
  FOR_RECORDS = 3 * SLOT_COUNT div 4;
  FRAMES_BYTES = 16 * SizeOf(CodePointer);   { its call stack: except.inc }
  { a call: its thread's threadvars and first heap blocks }
  CALL_ROOM = 256 * 1024;
  { a thread: its stack (4 MB), its threadvars and first heap blocks }
  THREAD_ROOM = 5 * 1024 * 1024;
  { the first one, libgcc_s too }
  FIRST_ROOM = 8 * 1024 * 1024;

type
  TSlot = record
    case Boolean of
      False: (b: array[0..SLOT_BYTES - 1] of Byte);
      True: (q: QWord);
  end;

var
  { one more: the first on a multiple of 16 }
  slotsRaw: array[0..SLOT_COUNT] of TSlot;
  first: Pointer;
  used: array[0..SLOT_COUNT - 1] of LongInt;
  hint: LongInt = 0;
  installed: LongInt = 0;
  ended: LongInt = 0;          { a thread of ours has ended }
  old: TMemoryManager;
  oldInit: procedure;
  entering: LongInt = 0;       { a thread is in RoomForCall }
  later: Pointer = nil;        { blocks to free, each with the next }
  begun: LongInt = 0;          { threads that have their threadvars }

threadvar
  raising: LongInt;            { blocks a raise from here may still take }
  seen: LongInt;               { begun, when this thread went to create one }

function Mine(p: Pointer): Boolean; inline;
begin
  { the outer PtrUInt: on 32 bits FreePascal subtracts in 64, with a sign }
  Result := PtrUInt(PtrUInt(p) - PtrUInt(first)) < PtrUInt(SLOT_COUNT * SLOT_BYTES);
end;

{ the system has no memory: a slot for a small block, else EOutOfMemory }
function Scarce(size: PtrUInt): Pointer;
var i, k, most: LongInt;
begin
  if size <= SLOT_BYTES then begin
    most := FOR_ALL;
    if (size = SizeOf(TExceptObject)) or (size = FRAMES_BYTES) then begin
      most := FOR_RECORDS;
      if raising > 0 then begin most := SLOT_COUNT; Dec(raising); end;
    end;
    for i := 1 to most do begin
      k := LongInt(LongWord(InterlockedIncrement(hint)) mod LongWord(most));
      if InterlockedCompareExchange(used[k], 1, 0) = 0 then begin
        { FreePascal's Interlocked functions order nothing else on ARM }
        ReadWriteBarrier;
        Exit(first + k * SLOT_BYTES);
      end;
    end;
  end;
  Result := nil;
  raising := 2;
  OutOfMemoryError;
end;

function RGetMem(size: PtrUInt): Pointer;
begin
  Result := SysGetMem(size);
  if Result = nil then Result := Scarce(size);
end;

function RAllocMem(size: PtrUInt): Pointer;
begin
  Result := SysAllocMem(size);
  if Result = nil then begin
    Result := Scarce(size);
    FillChar(Result^, SLOT_BYTES, 0);
  end;
end;

function RFreeMem(p: Pointer): PtrUInt;
begin
  if not Mine(p) then Exit(SysFreeMem(p));
  ReadWriteBarrier;
  InterlockedExchange(used[(p - first) div SLOT_BYTES], 0);
  Result := SLOT_BYTES;
end;

function RFreeMemSize(p: Pointer; size: PtrUInt): PtrUInt;
begin
  if not Mine(p) then Exit(SysFreeMemSize(p, size));
  { as SysFreeMemSize: nothing is freed for a size of 0 }
  if size = 0 then Exit(0);
  Result := RFreeMem(p);
end;

function RMemSize(p: Pointer): PtrUInt;
begin
  if Mine(p) then Result := SLOT_BYTES else Result := SysMemSize(p);
end;

{ SysReAllocMem frees the old block even when it gets no new one: here it
  stays, since the caller still holds it when the exception passes }
function RReAllocMem(var p: Pointer; size: PtrUInt): Pointer;
{ heap.inc's blocksize and maxblocksize: a small block grows as it does there }
const BLOCK = {$ifdef cpu64}32{$else}16{$endif}; MAX_FIXED = 512 + BLOCK;
var q: Pointer; had, want: PtrUInt;
begin
  if size = 0 then begin
    if p <> nil then begin RFreeMem(p); p := nil; end;
  end else if p = nil then
    p := RGetMem(size)
  else begin
    if Mine(p) then begin
      if size <= SLOT_BYTES then Exit(p);
      had := SLOT_BYTES; want := size;
    end else begin
      if SysTryResizeMem(p, size) then Exit(p);
      had := SysMemSize(p);
      want := size;
      if (had < MAX_FIXED) and (want < 2 * had + BLOCK) then want := 2 * had + BLOCK;
    end;
    q := SysGetMem(want);
    if q = nil then q := RGetMem(size);
    if had > size then had := size;
    Move(p^, q^, had);
    RFreeMem(p);
    p := q;
  end;
  Result := p;
end;

{ in every new thread, once its threadvars are there: the wide strings'
  hook, the only one the runtime calls then on every processor (it calls
  the memory manager's InitThread on a few) }
procedure RInitThread;
begin
  if oldInit <> nil then oldInit();
  InterlockedIncrement(begun);
end;

procedure InstallReserve;
var m: TMemoryManager; w: TUnicodeStringManager;
begin
  if InterlockedExchange(installed, 1) <> 0 then Exit;
  first := Pointer((PtrUInt(@slotsRaw[0]) + 15) and not PtrUInt(15));
  GetMemoryManager(old);
  if old.GetMem <> @SysGetMem then begin installed := 0; Exit; end;
  m := old;
  m.GetMem := @RGetMem; m.AllocMem := @RAllocMem; m.ReAllocMem := @RReAllocMem;
  m.FreeMem := @RFreeMem; m.FreeMemSize := @RFreeMemSize; m.MemSize := @RMemSize;
  SetMemoryManager(m);
  GetUnicodeStringManager(w);
  Pointer(oldInit) := Pointer(w.ThreadInitProc);
  w.ThreadInitProc := @RInitThread;
  SetUnicodeStringManager(w);
  ReturnNilIfGrowHeapFails := True;
end;

{ the C library's: FreePascal's fpMmap keeps its error in a threadvar. The
  offset is 32 or 64 bits on a 32-bit system (glibc, musl), in one register
  or two words of the stack: zeros for all of them }
function cmmap(a: Pointer; n: SizeUInt; prot, flags, fd: LongInt; off, off2, off3: PtrInt): Pointer; cdecl; external 'c' name 'mmap';
function cmunmap(a: Pointer; n: SizeUInt): LongInt; cdecl; external 'c' name 'munmap';
function cyield: LongInt; cdecl; external 'c' name 'sched_yield';

{ writable, so that every limit on memory counts it; never touched }
function Fits(size: SizeUInt): Boolean;
var p: Pointer;
begin
  p := cmmap(nil, size, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0, 0, 0);
  Result := p <> MAP_FAILED;
  if Result then cmunmap(p, size);
end;

{ the blocks FreeOrLater left }
procedure FreeLater;
var p, q: Pointer;
begin
  p := InterlockedExchange(later, nil);
  while p <> nil do begin
    q := PPointer(p)^;
    FreeMem(p);
    p := q;
  end;
end;

{ one thread at a time, up to where this one has its threadvars (the first
  use of one makes them all): two do not count on the same room }
function RoomForCall: Boolean;
begin
  while InterlockedCompareExchange(entering, 1, 0) <> 0 do cyield;
  Result := Fits(CALL_ROOM);
  if Result then raising := 0;
  InterlockedExchange(entering, 0);
  if Result and (later <> nil) then FreeLater;
end;

procedure FreeOrLater(p: Pointer);
var q: Pointer;
begin
  if p = nil then Exit;
  if RoomForCall then begin FreeMem(p); Exit; end;
  repeat
    q := later;
    PPointer(p)^ := q;
    ReadWriteBarrier;
  until InterlockedCompareExchange(later, p, q) = q;
end;

function Nothing(p: Pointer): PtrInt;
begin
  Result := 0;
end;

function RoomForThread: Boolean;
var t, id: TThreadID;
begin
  if installed = 0 then Exit(True);
  if ended = 0 then begin
    { a thread that only ends, while there is room for libgcc_s }
    if not Fits(FIRST_ROOM) then Exit(False);
    id := TThreadID(0);
    t := BeginThread(@Nothing, nil, id);
    if t = TThreadID(0) then Exit(False);
    WaitForThreadTerminate(t, 0); CloseThread(t);
    ended := 1;
  end;
  seen := begun;
  Result := Fits(THREAD_ROOM);
end;

procedure ThreadBegun;
var t: TTimeSpec; i: Integer;
begin
  if installed = 0 then Exit;
  { 0.1 s at most, whatever became of it }
  for i := 1 to 1000 do begin
    if begun <> seen then Exit;
    t.tv_sec := 0; t.tv_nsec := 20000;
    fpNanoSleep(@t, nil);
  end;
end;
{$else}
procedure InstallReserve;
begin
end;

function RoomForCall: Boolean;
begin
  Result := True;
end;

function RoomForThread: Boolean;
begin
  Result := True;
end;

procedure ThreadBegun;
begin
end;

procedure FreeOrLater(p: Pointer);
begin
  FreeMem(p);
end;
{$endif}

end.
