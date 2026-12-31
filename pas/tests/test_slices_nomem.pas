{ No memory in the middle of a JPEG 2000 codestream's slices on threads
  (pjaj2kcs's RunSlices), and again when the error is written down: no
  thread is left running, nothing freed is used, and what comes back is
  right or an error, never wrong.

  The memory manager is wrapped: the allocation `failAt` raises
  EOutOfMemory, and so do the next `failMore` of the same thread. What is freed is overwritten.

    test_slices_nomem <steps> <codestream (.j2k) with several tiles>...
  with PJA_J2K_SLICE set, so that small files have several slices. }
program test_slices_nomem;
{$I ../pja.inc}
uses {$ifdef unix} cthreads, {$endif} SysUtils, Classes, pjathread, pjaj2kcs, pjaj2km;

var
  old: TMemoryManager;
  tmOld: TThreadManager;
  failAt: LongInt = 0;             { allocations to go; 0 or less: none fails }
  failMore: LongInt = 0;
  allocs: LongInt = 0;
  raised: LongInt = 0;
  alive: LongInt = 0;
  threads: LongInt = 0;            { created in all }

threadvar
  mine: LongInt;

{ True: this allocation has to fail. Never an exception's record nor its call
  stack: without them the runtime ends the program, and the libraries keep
  slots for them (pjareserve) }
function Scarce(size: PtrUInt): Boolean;
begin
  InterLockedIncrement(allocs);
  if (size = SizeOf(TExceptObject)) or (size = 16 * SizeOf(CodePointer)) then Exit(False);
  Result := False;
  if mine > 0 then begin Dec(mine); Result := True; end
  else if (failAt > 0) and (InterLockedDecrement(failAt) = 0) then begin mine := failMore; Result := True; end;
  if Result then InterLockedIncrement(raised);
end;

function TGetMem(size: PtrUInt): Pointer;
begin if Scarce(size) then OutOfMemoryError; Result := old.GetMem(size); end;
function TAllocMem(size: PtrUInt): Pointer;
begin if Scarce(size) then OutOfMemoryError; Result := old.AllocMem(size); end;
function TFreeMem(p: Pointer): PtrUInt;
begin if p <> nil then FillChar(p^, old.MemSize(p), $F1); Result := old.FreeMem(p); end;
function TFreeMemSize(p: Pointer; size: PtrUInt): PtrUInt;
begin if size = 0 then Exit(0); Result := TFreeMem(p); end;
function TReAllocMem(var p: Pointer; size: PtrUInt): Pointer;
begin if (size > 0) and Scarce(size) then OutOfMemoryError; Result := old.ReAllocMem(p, size); end;

type
  PStart = ^TStart;
  TStart = record fn: TThreadFunc; p: Pointer; end;

threadvar
  counted: Boolean;

procedure ThreadGone;
begin
  if not counted then Exit;
  counted := False;
  InterLockedDecrement(alive);
end;

{ a thread ends by returning or through EndThread, as the system has it }
function CountedMain(p: Pointer): PtrInt;
var a: TStart;
begin
  a := PStart(p)^; old.FreeMem(p);
  counted := True;
  Result := a.fn(a.p);
  ThreadGone;
end;

function CountedBegin(sa: Pointer; stackSize: PtrUInt; fn: TThreadFunc; p: Pointer;
                      flags: DWord; var id: TThreadID): TThreadID;
var a: PStart;
begin
  InterLockedIncrement(alive); InterLockedIncrement(threads);
  a := old.GetMem(SizeOf(TStart)); a^.fn := fn; a^.p := p;
  Result := TThreadID(0);
  try
    Result := tmOld.BeginThread(sa, stackSize, @CountedMain, a, flags, id);
  finally
    if Result = TThreadID(0) then begin InterLockedDecrement(alive); old.FreeMem(a); end;
  end;
end;

procedure CountedEnd(code: DWord);
begin ThreadGone; tmOld.EndThread(code); end;

function ReadFile(const f: string): TBytes; var s: TFileStream;
begin s := TFileStream.Create(f, fmOpenRead or fmShareDenyNone); try Result := nil; SetLength(Result, s.Size);
  if s.Size > 0 then s.ReadBuffer(Result[0], s.Size); finally s.Free; end; end;

function Same(const a, b: TBytes): Boolean;
begin Result := (Length(a) = Length(b)) and ((Length(a) = 0) or CompareMem(@a[0], @b[0], Length(a))); end;

var
  mm: TMemoryManager; tm: TThreadManager; name: string;
  i, steps, s, more, total, cells, errors, failures, hits: Integer; enc, ok: Boolean;
  d, st, o, back: TBytes; why: string;

  procedure Check(good: Boolean; const what: string);
  begin
    if good then Exit;
    Inc(failures);
    if failures <= 20 then
      Writeln('  FAIL ', what, '  ', name, ' enc ', enc, ' step ', s, ' more ', more);
  end;

  procedure Run;
  begin
    o := nil; ok := False; why := '';
    try
      if enc then ok := J2kMode1Encode(d, 0, Length(d), 4, False, o, why) = m1Ok
      else ok := J2kMode1Decode(st, Length(d), 4, o) = m1Ok;
    except
      on E: EOutOfMemory do ok := False;
    end;
    failAt := 0; mine := 0;
  end;

type
  TNothing = class(TJoinThread)
    procedure Execute; override;
  end;
procedure TNothing.Execute; begin end;

  { each allocation of a thread's creation refused in its turn: an exception,
    and the threads after it work (FreePascal's TThread.Destroy, run for a
    TThread.Create that did not, ends the lock all threads share) }
  procedure ThreadsAfterFailure;
  var k, tries, refused: Integer; t: TNothing; susp: Boolean;
  begin
    name := 'a thread'; refused := 0;
    for susp in Boolean do
      for k := 1 to 12 do begin
        s := k; t := nil; failMore := 0; failAt := k;
        try
          t := TNothing.Create(susp);
          failAt := 0;
          if susp then t.Start;
        except
          on E: Exception do Inc(refused);
        end;
        failAt := 0; mine := 0;
        if t <> nil then begin t.Join; t.Free; end;
        for tries := 1 to 2 do begin
          Inc(cells);
          try
            t := TNothing.Create(True); t.Start; t.Join; t.Free;
          except
            on E: Exception do Check(False, 'after a thread refused: ' + E.ClassName + ': ' + E.Message);
          end;
        end;
      end;
    { on Windows only the object is on this heap: one for each way }
    Check(refused >= 2, 'no thread was refused');
    Check(alive = 0, 'threads left running');
    Writeln('threads refused: ', refused);
  end;

begin
  J2kTestSlicesFromEnv;
  steps := StrToInt(ParamStr(1));
  GetThreadManager(tmOld); tm := tmOld;
  tm.BeginThread := @CountedBegin; tm.EndThread := @CountedEnd;
  SetThreadManager(tm);
  GetMemoryManager(old); mm := old;
  mm.GetMem := @TGetMem; mm.AllocMem := @TAllocMem; mm.ReAllocMem := @TReAllocMem;
  mm.FreeMem := @TFreeMem; mm.FreeMemSize := @TFreeMemSize;
  SetMemoryManager(mm);
  cells := 0; failures := 0; errors := 0; hits := 0; s := 0; more := 0;
  ThreadsAfterFailure;
  for i := 2 to ParamCount do begin
    d := ReadFile(ParamStr(i)); name := ExtractFileName(ParamStr(i));
    enc := True; Run; st := o;
    Check(ok, 'no failure asked for (' + why + ')');
    for enc in Boolean do begin
      allocs := 0; Run; total := allocs;
      Check(ok, 'no failure asked for (' + why + ')');
      for more := 0 to 3 do
        for s := 1 to steps do begin
          raised := 0;
          failMore := more;
          failAt := 1 + Int64(s - 1) * total div steps;
          Run;
          Inc(cells);
          if raised > 0 then Inc(hits);
          Check(alive = 0, IntToStr(alive) + ' threads left running');
          { they use what was freed: nothing after this can be trusted }
          if alive > 0 then Halt(1);
          if not ok then Inc(errors)
          else if enc then begin
            back := nil;
            Check((J2kMode1Decode(o, Length(d), 1, back) = m1Ok) and Same(back, d), 'a wrong stream taken for good');
          end else Check(Same(o, d), 'a wrong file taken for good');
        end;
    end;
  end;
  SetMemoryManager(old);
  SetThreadManager(tmOld);
  Writeln('no memory in the slices: ', cells, ' cells, ', hits, ' with a failure, ', errors, ' errors given back, ', threads, ' threads, ', failures, ' failures');
  if (failures > 0) or (hits < cells div 2) or (errors = 0) or (threads < cells) then Halt(1);
end.
