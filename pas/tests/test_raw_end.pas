{ The raw bytes' decoder (pjamodel.CodeRaw) and the end of its input:

  - a good stream never reads past its input: random bytes, text and runs of
    one byte, of many lengths, come back and leave the decoder within it (the
    C loop, the C loop a piece at a time, and the Pascal one);
  - a stream whose length was damaged, far more bytes than it has: it stops
    soon after the input ends, the bytes it did have are given back and the
    rest are zeros, the same by the three roads;
  - the same through Decompress, as a file that went as bytes.

    test_raw_end }
program test_raw_end;
{$I ../pja.inc}
uses {$ifdef unix} cthreads, {$endif} SysUtils, pjaarith, pjamodel, pjacodec, pjav7;

const
  HUGE_LEN = 24 * 1024 * 1024;
  { what may come out between the input's end and the stop: at most some 3000
    bytes for each byte read past it }
  STOP_WITHIN = 1024 * 1024;

var cells, failures: Integer;

procedure Check(ok: Boolean; const what: string);
begin
  Inc(cells);
  if not ok then begin Inc(failures); Writeln('  FAIL ', what); end;
end;

function Sample(kind, n: Integer): TBytes;
var i: Integer; s: Cardinal;
begin
  Result := nil; SetLength(Result, n);
  s := 12345 + Cardinal(n);
  for i := 0 to n - 1 do begin
    s := Cardinal(QWord(s) * 1103515245 + 12345);
    case kind of
      0: Result[i] := Byte(s shr 16);
      1: Result[i] := Ord('a') + (s shr 16) mod 5;
      2: Result[i] := 0;
      else Result[i] := 255;
    end;
  end;
end;

var
  loopC: TRawCode;       { pjav7's }
  trueLen: SizeInt;      { what CutLoop encodes }

{ RawCode for a stream that says more bytes than it has }
procedure CutLoop(encoding: Boolean; coder: Pointer; o0, o1: PAdaptiveBit; var o2: TRawO2; raw: PByte; len: SizeInt);
begin
  loopC(encoding, coder, o0, o1, o2, raw, trueLen);
end;

{ data's raw stream; one that says it has lie bytes, when that is not 0 }
function Stream(const data: TBytes; lie: SizeInt): TBytes;
var cd: TCoder; d: TBytes;
begin
  d := Copy(data, 0, Length(data));
  cd.InitEncoder;
  if lie > 0 then begin
    trueLen := Length(d);
    SetLength(d, lie);
    RawCode := @CutLoop;
  end;
  CodeRaw(cd, d, MaxInt);
  RawCode := loopC;
  Result := cd.enc.Finish;
end;

{ road 0: the C loop; 1: in pieces; 2: the Pascal loop }
function Decoded(const s: TBytes; road: Integer; out within: Boolean): TBytes;
var cd: TCoder; rp: TRawPieces; ok: Boolean; step: SizeInt;
begin
  Result := nil;
  cd.InitDecoder(s, 0);
  if road = 1 then begin
    ok := RawPieceStart(cd, HUGE_LEN, rp);
    step := 1000;
    while ok and (rp.decoded < rp.len) do begin RawPieceMore(cd, rp, rp.decoded + step); step := 2 * step; end;
    Result := rp.raw;
  end else begin
    if road = 2 then RawCode := nil;
    ok := CodeRaw(cd, Result, HUGE_LEN);
    RawCode := loopC;
  end;
  Check(ok, 'refused');
  within := cd.dec.p <= cd.dec.e;
end;

function Same(const a, b: TBytes; n: SizeInt): Boolean;
begin
  Result := (Length(a) >= n) and (Length(b) >= n) and ((n = 0) or CompareMem(@a[0], @b[0], n));
end;

const
  LENGTHS_TRIED: array[0..13] of Integer = (0, 1, 2, 3, 4, 5, 63, 64, 65, 500, 4095, 4097, 70000, 300000);
var
  kind, k, road: Integer; d, s, b, first, file_: TBytes; within: Boolean; i: SizeInt; name: string; r: TCodecResult;
begin
  loopC := RawCode;
  Check((RawCode <> nil) and RawPieceable, 'the C loop is not linked');
  for kind := 0 to 3 do for k := 0 to High(LENGTHS_TRIED) do begin
    d := Sample(kind, LENGTHS_TRIED[k]);
    s := Stream(d, 0);
    for road := 0 to 2 do begin
      name := Format('kind %d, %d bytes, road %d', [kind, LENGTHS_TRIED[k], road]);
      b := Decoded(s, road, within);
      Check((Length(b) = Length(d)) and Same(b, d, Length(d)), name + ': not back');
      Check(within, name + ': read past its input');
    end;
  end;
  for kind := 0 to 3 do begin
    d := Sample(kind, 500);
    s := Stream(d, HUGE_LEN);
    first := nil;
    for road := 0 to 2 do begin
      name := Format('length damaged, kind %d, road %d', [kind, road]);
      b := Decoded(s, road, within);
      Check(Length(b) = HUGE_LEN, name + ': length');
      Check(Same(b, d, Length(d)), name + ': the bytes it had');
      i := Length(b);
      while (i > 0) and (b[i - 1] = 0) do Dec(i);
      Check(i <= Length(d) + STOP_WITHIN, Format('%s: went on to byte %d', [name, i]));
      if road = 0 then first := b else Check(Same(b, first, HUGE_LEN), name + ': other bytes than road 0');
    end;
    { version 6, BYTES }
    file_ := nil; SetLength(file_, 2 + Length(s));
    file_[0] := 6; file_[1] := 2;
    Move(s[0], file_[2], Length(s));
    r := Decompress(file_, b, HUGE_LEN);
    Check(r.Ok and Same(b, first, HUGE_LEN), Format('kind %d: through Decompress', [kind]));
  end;
  Writeln(cells, ' cells, ', failures, ' failures');
  if (failures > 0) or (cells < 300) then Halt(1);
end.
